defmodule Finance.DirectDebits.Pain008Importer do
  @moduledoc """
  Imports SEPA pain.008 direct debit files.

  pain.008 files are payment orders, not account statements, so nothing is
  written to the ledger. The importer creates or refreshes the mandates the
  file references and stores every contained debit as a draft collection.

  The creditor account is matched through the `CdtrAcct` IBAN; accounts the
  file does not name fall back to the `:account_id` option. The collection
  date comes from `ReqdColltnDt`, the mandate date from `DtOfSgntr`. Namespace
  prefixes (`ns2:`, `S:`, …) are tolerated, like in the camt importer.
  """

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.DirectDebits
  alias Finance.Transactions.ImportWriter

  @spec import(Scope.t(), binary(), keyword()) :: map()
  def import(%Scope{} = scope, binary, opts \\ []) when is_binary(binary) do
    binary = strip_bom(binary)
    accounts = Accounts.list_accounts(scope)
    by_iban = accounts |> Enum.reject(&is_nil(&1.iban)) |> Map.new(&{normalize_iban(&1.iban), &1})
    default_account = Enum.find(accounts, &(to_string(&1.id) == to_string(opts[:account_id])))

    rows =
      binary
      |> blocks("PmtInf")
      |> Enum.flat_map(fn pmt_inf ->
        context = %{
          creditor_id: creditor_id!(pmt_inf),
          collection_date: parse_date(text(pmt_inf, "ReqdColltnDt")),
          account: creditor_account(pmt_inf, default_account, by_iban),
          sequence_type: sequence_type(pmt_tp_inf(pmt_inf)),
          local_instrument: local_instrument(pmt_tp_inf(pmt_inf))
        }

        pmt_inf
        |> blocks("DrctDbtTxInf")
        |> Enum.map(&{&1, context})
      end)

    if rows == [] do
      empty_result()
    else
      {imported, skipped, mandates, errors} =
        rows
        |> Enum.with_index(1)
        |> Enum.reduce({0, 0, MapSet.new(), []}, fn {row, index}, acc ->
          import_row(row, index, scope, acc)
        end)

      %{
        imported: imported,
        skipped: skipped,
        mandates: MapSet.size(mandates),
        errors: Enum.sort_by(errors, &elem(&1, 0)),
        format: :pain008
      }
    end
  end

  defp empty_result do
    %{
      imported: 0,
      skipped: 0,
      mandates: 0,
      errors: [{1, "keine pain.008-Lastschriften gefunden"}],
      format: :pain008
    }
  end

  defp import_row({block, context}, index, scope, {imported, skipped, mandates, errors}) do
    case import_transaction(block, context, scope) do
      {:ok, :imported, mandate_key} ->
        {imported + 1, skipped, MapSet.put(mandates, mandate_key), errors}

      {:ok, :skipped, mandate_key} ->
        {imported, skipped + 1, MapSet.put(mandates, mandate_key), errors}

      {:error, reason} ->
        {imported, skipped, mandates, [{index, reason} | errors]}
    end
  end

  defp import_transaction(block, context, scope) do
    with {:ok, account} <- require_account(context.account),
         {:ok, mandate_attrs} <- mandate_attrs(block, context),
         {:ok, mandate} <- DirectDebits.upsert_mandate(scope, mandate_attrs),
         {:ok, collection_attrs} <- collection_attrs(block, context, account, mandate),
         result <- store_collection(scope, collection_attrs) do
      case result do
        {:ok, outcome} ->
          {:ok, outcome, {mandate.creditor_id, mandate.mandate_reference}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp store_collection(scope, attrs) do
    if DirectDebits.duplicate_collection?(scope, attrs) do
      {:ok, :skipped}
    else
      case DirectDebits.create_collection(scope, attrs) do
        {:ok, _collection} -> {:ok, :imported}
        {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset_message(changeset)}
        {:error, reason} -> {:error, error_message(reason)}
      end
    end
  end

  ## Row attrs

  defp mandate_attrs(block, context) do
    with {:ok, creditor_id} <- require_text(context.creditor_id, "Gläubiger-ID fehlt"),
         {:ok, reference} <- require_text(text(block, "MndtId"), "Mandatsreferenz fehlt"),
         {:ok, mandate_date} <-
           require_date(parse_date(text(block, "DtOfSgntr")), "Mandatsdatum fehlt"),
         {:ok, debtor_name} <-
           require_text(dbtr_text(block, "Nm"), "Name des Zahlungspflichtigen fehlt"),
         {:ok, debtor_iban} <-
           require_text(dbtr_acct_text(block, "IBAN"), "IBAN des Zahlungspflichtigen fehlt") do
      {:ok,
       %{
         "creditor_id" => creditor_id,
         "mandate_reference" => reference,
         "debtor_name" => debtor_name,
         "debtor_iban" => debtor_iban,
         "debtor_bic" => dbtr_agt_text(block, "BIC"),
         "mandate_date" => mandate_date,
         "sequence_type" => sequence_type(pmt_tp_inf(block)) || context.sequence_type,
         "local_instrument" => local_instrument(pmt_tp_inf(block)) || context.local_instrument,
         "active" => true
       }}
    end
  end

  defp collection_attrs(block, context, account, mandate) do
    with {:ok, amount} <- require_amount(text(block, "InstdAmt")),
         {:ok, collection_date} <-
           require_date(context.collection_date, "Fälligkeitsdatum (ReqdColltnDt) fehlt") do
      {:ok,
       %{
         "account_id" => account.id,
         "mandate_id" => mandate.id,
         "creditor_id" => mandate.creditor_id,
         "mandate_reference" => mandate.mandate_reference,
         "mandate_date" => mandate.mandate_date,
         "debtor_name" => mandate.debtor_name,
         "debtor_iban" => mandate.debtor_iban,
         "debtor_bic" => mandate.debtor_bic,
         "sequence_type" => mandate.sequence_type,
         "local_instrument" => mandate.local_instrument,
         "amount" => amount,
         "currency" => currency(block) || "EUR",
         "remittance" => remittance(block),
         "end_to_end_id" => text(block, "EndToEndId"),
         "collection_date" => collection_date
       }}
    end
  end

  ## pain.008 structure

  defp creditor_account(pmt_inf, default_account, by_iban) do
    iban = pmt_inf |> block("CdtrAcct") |> text("IBAN")
    Map.get(by_iban, normalize_iban(iban)) || default_account
  end

  defp creditor_id!(pmt_inf) do
    case block(pmt_inf, "CdtrSchmeId") do
      nil ->
        nil

      block ->
        block
        |> all_text("Id")
        |> Enum.reverse()
        |> Enum.find(&creditor_id?/1)
    end
  end

  # A creditor ID looks like DE98ZZZ09999999999: country, check digits,
  # business code, national identifier.
  defp creditor_id?(value),
    do: Regex.match?(~r/^[A-Za-z]{2}\d{2}[A-Za-z0-9]{3}[A-Za-z0-9]+$/, value)

  defp pmt_tp_inf(xml), do: block(xml, "PmtTpInf")

  defp sequence_type(nil), do: nil

  defp sequence_type(pmt_tp_inf) do
    case text(pmt_tp_inf, "SeqTp") do
      nil -> nil
      value -> String.upcase(value)
    end
  end

  defp local_instrument(nil), do: nil

  defp local_instrument(pmt_tp_inf) do
    case block(pmt_tp_inf, "LclInstrm") do
      nil ->
        nil

      block ->
        (text(block, "Cd") || text(block, "Prtry"))
        |> case do
          nil -> nil
          value -> String.upcase(value)
        end
    end
  end

  defp dbtr_text(block, tag), do: block |> block("Dbtr") |> text(tag)
  defp dbtr_acct_text(block, tag), do: block |> block("DbtrAcct") |> text(tag)
  defp dbtr_agt_text(block, tag), do: block |> block("DbtrAgt") |> text(tag)

  defp remittance(block) do
    block |> all_text("Ustrd") |> Enum.join("\n") |> ImportWriter.blank_to_nil()
  end

  defp currency(block) do
    case Regex.run(~r/<(?:\w+:)?InstdAmt\b[^>]*Ccy="([^"]+)"/i, block) do
      [_, currency] -> currency
      _ -> nil
    end
  end

  ## Validation helpers

  defp require_account(nil), do: {:error, "kein passendes Konto für den Einzug gefunden"}
  defp require_account(account), do: {:ok, account}

  defp require_text(nil, message), do: {:error, message}
  defp require_text("", message), do: {:error, message}
  defp require_text(value, _message), do: {:ok, value}

  defp require_date(nil, message), do: {:error, message}
  defp require_date(date, _message) when is_struct(date, Date), do: {:ok, date}

  defp require_amount(nil), do: {:error, "Betrag fehlt"}

  defp require_amount(value) do
    case ImportWriter.parse_amount(value) do
      {:ok, %Decimal{} = amount} -> {:ok, amount}
      _ -> {:error, "ungültiger Betrag: #{inspect(value)}"}
    end
  end

  defp parse_date(nil), do: nil

  defp parse_date(value) do
    value
    |> String.slice(0, 10)
    |> Date.from_iso8601()
    |> case do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp changeset_message(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {field, {message, _opts}} -> "#{field}: #{message}" end)
  end

  defp error_message(:mandate_inactive), do: "Mandat ist inaktiv"
  defp error_message(:mandate_not_found), do: "Mandat nicht gefunden"
  defp error_message(:account_not_found), do: "Konto nicht gefunden"
  defp error_message(reason), do: inspect(reason)

  ## XML helpers

  defp blocks(xml, tag) do
    Regex.scan(~r/<(?:\w+:)?#{tag}\b[^>]*>(.*?)<\/(?:\w+:)?#{tag}>/is, xml)
    |> Enum.map(&Enum.at(&1, 1))
  end

  defp block(nil, _tag), do: nil

  defp block(xml, tag) do
    case Regex.run(~r/<(?:\w+:)?#{tag}\b[^>]*>(.*?)<\/(?:\w+:)?#{tag}>/is, xml) do
      [_, inner] -> inner
      _ -> nil
    end
  end

  defp text(nil, _tag), do: nil

  defp text(xml, tag) do
    case block(xml, tag) do
      nil -> nil
      inner -> inner |> strip_tags() |> unescape()
    end
  end

  defp all_text(nil, _tag), do: []

  defp all_text(xml, tag) do
    ~r/<(?:\w+:)?#{tag}\b[^>]*>(.*?)<\/(?:\w+:)?#{tag}>/is
    |> Regex.scan(xml)
    |> Enum.map(fn [_, value] -> value |> strip_tags() |> unescape() end)
  end

  defp strip_tags(value) do
    value
    |> then(&Regex.replace(~r/<[^>]+>/, &1, ""))
    |> String.trim()
  end

  defp unescape(value) do
    value
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
  end

  defp normalize_iban(nil), do: nil

  defp normalize_iban(iban) when is_binary(iban) do
    iban |> String.replace(~r/\s+/, "") |> String.upcase()
  end

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
