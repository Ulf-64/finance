defmodule Finance.Transactions.PaypalImporter do
  @moduledoc """
  Imports PayPal's German activity download ("Aktivitätsdownload",
  "Alle Transaktionen", CSV).

  The import mirrors the PayPal balance: every row that PayPal marks as
  `Soll` or `Haben` in "Auswirkung auf Guthaben" becomes a booking, rows
  without balance impact (e.g. `Memo`) are skipped. A purchase funded by
  direct debit therefore yields two bookings — the payment to the merchant
  and the "Bankgutschrift auf PayPal-Konto" that pulls the money from the
  bank account — and the account balance stays correct.

  The PayPal transaction code is stored as `external_id` and appended to the
  purpose, so two identical purchases on the same day do not collapse in the
  dedup index while a repeated import is still skipped.
  """

  NimbleCSV.define(__MODULE__.Parser, separator: ",", escape: "\"")

  alias Finance.Transactions.ImportWriter
  alias __MODULE__.Parser

  @balance_impacts ["Soll", "Haben"]

  @doc "Returns true when the CSV header is a PayPal activity download."
  def paypal?(content) do
    header = content |> String.split(["\r\n", "\n"], parts: 2) |> hd()

    String.contains?(header, "\"Transaktionscode\"") and
      String.contains?(header, "\"Auswirkung auf Guthaben\"")
  end

  @spec import(binary(), keyword()) :: ImportWriter.result()
  def import(binary, opts) do
    [header | rows] = binary |> strip_bom() |> Parser.parse_string(skip_headers: false)
    index = header |> Enum.with_index() |> Map.new()

    rows
    |> Enum.with_index(2)
    |> Enum.map(fn {row, line} -> {line, row_to_attrs(row, index)} end)
    |> Enum.reject(fn {_line, result} -> result == :skip end)
    |> ImportWriter.write(opts)
    |> Map.put(:format, :paypal)
  end

  defp row_to_attrs(row, index) do
    field = fn column ->
      row |> Enum.at(Map.fetch!(index, column)) |> ImportWriter.blank_to_nil()
    end

    if field.("Auswirkung auf Guthaben") in @balance_impacts do
      with {:ok, date} <- parse_date(field.("Datum")),
           {:ok, %Decimal{} = amount} <- parse_amount(field.("Netto")) do
        code = field.("Transaktionscode")
        name = field.("Name")
        {payer, payee} = if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}

        {:ok,
         %{
           booking_date: date,
           value_date: date,
           amount: amount,
           currency: field.("Währung"),
           payer: payer,
           payee: payee,
           purpose: purpose(field.("Artikelbezeichnung"), field.("Betreff"), code),
           status: field.("Status"),
           transaction_type: field.("Typ"),
           customer_reference: field.("Rechnungsnummer"),
           external_id: code
         }}
      end
    else
      :skip
    end
  end

  defp purpose(item, subject, code) do
    [item, subject, code && "Transaktionscode " <> code]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.join("\n")
  end

  defp parse_date(value) do
    with [day, month, year] <- String.split(value || "", "."),
         {:ok, date} <- Date.from_iso8601("#{year}-#{month}-#{day}") do
      {:ok, date}
    else
      _ -> {:error, "ungültiges Datum: #{inspect(value)}"}
    end
  end

  defp parse_amount(value) do
    case ImportWriter.parse_amount(value) do
      {:ok, %Decimal{}} = ok -> ok
      _ -> {:error, "ungültiger Betrag: #{inspect(value)}"}
    end
  end

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
