defmodule Finance.Transactions.Import do
  @moduledoc """
  Dispatches an uploaded bank file to the right importer.

  Supported formats:

    * CSV (DKB, Hibiscus, MoneyMoney)
    * MoneyMoney XML property lists (transactions, accounts, portfolio, categories)
    * QIF
    * OFX/QFX
    * MT940 (`.sta`, `.mt940`, `.940`)
    * camt.052/.053 XML
    * PayPal activity download (German CSV)
    * Crypto.com Visa card history (CSV from the Crypto.com App)

  The format is detected by extension first, then by content. SEPA pain.001/
  pain.008 are payment orders, not statements, and are intentionally not
  handled here; pain.008 direct debits are imported by
  `Finance.DirectDebits.Pain008Importer`.
  """

  import Ecto.Query, only: [from: 2]

  alias Finance.Account
  alias Finance.MoneyMoney
  alias Finance.Repo

  alias Finance.Transactions.{
    CamtImporter,
    CryptoComCardImporter,
    CsvImporter,
    Mt940Importer,
    OfxImporter,
    PaypalImporter,
    QifImporter
  }

  @spec import(binary(), String.t() | nil, keyword()) :: map()
  def import(binary, filename \\ nil, opts \\ []) when is_binary(binary) do
    opts = Keyword.update(opts, :account_id, nil, &own_account_id(&1, opts[:user_id]))

    case detect(binary, filename) do
      :csv -> CsvImporter.import(binary, opts)
      :moneymoney -> MoneyMoney.import(binary, opts)
      :qif -> QifImporter.import(binary, opts)
      :ofx -> OfxImporter.import(binary, opts)
      :mt940 -> Mt940Importer.import(binary, opts)
      :camt -> CamtImporter.import(binary, opts)
      :paypal -> PaypalImporter.import(binary, opts)
      :crypto_com_card -> CryptoComCardImporter.import(binary, opts)
    end
  end

  # The target account comes from the upload form; the importers write rows
  # with `insert_all`, so a forged id would land in someone else's account.
  # Like `Finance.Statements.create/3`, a foreign account is dropped.
  defp own_account_id(nil, _user_id), do: nil

  defp own_account_id(account_id, user_id) do
    if Repo.exists?(from a in Account, where: a.id == ^account_id and a.user_id == ^user_id),
      do: account_id,
      else: nil
  end

  defp detect(binary, filename) do
    extension =
      filename
      |> to_string()
      |> Path.extname()
      |> String.downcase()

    content = binary |> strip_bom() |> String.trim_leading()

    cond do
      extension == ".qif" or String.starts_with?(content, "!Type:") ->
        :qif

      extension in [".ofx", ".qfx"] or ofx?(content) ->
        :ofx

      extension in [".sta", ".mt940", ".940"] or String.starts_with?(content, ":20:") ->
        :mt940

      extension == ".plist" or MoneyMoney.plist?(content) ->
        :moneymoney

      camt?(content) ->
        :camt

      PaypalImporter.paypal?(content) ->
        :paypal

      CryptoComCardImporter.crypto_com?(content) ->
        :crypto_com_card

      true ->
        :csv
    end
  end

  defp ofx?(content) do
    String.contains?(content, "<OFX>") or String.contains?(content, "OFXHEADER:")
  end

  defp camt?(content) do
    String.contains?(content, "camt.05") and String.contains?(content, "<Document")
  end

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
