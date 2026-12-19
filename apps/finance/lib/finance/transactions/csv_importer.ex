defmodule Finance.Transactions.CsvImporter do
  @moduledoc """
  Imports bank transactions from CSV.

  The format is detected from the header, so the same upload button accepts:

    * **DKB** exports (preamble + `Buchungsdatum;…`)
    * **Hibiscus/Jameica** default CSV exports (`Gegenkonto IBAN;…`)
    * **MoneyMoney** CSV exports, German or English header
      (`Datum;Wertstellung;Kategorie;Name;…`)

  Semicolon and comma separators, UTF-8 and Latin-1, and German or English
  dates/amounts are supported. Hibiscus/MoneyMoney categories are not mapped to
  app categories — the rules assign them from the booking text.
  The pipeline is the same for every format:

    1. Parse each row → either valid attrs or a `{line, reason}` error.
    2. Validate against the `Transaction` changeset (catches required fields).
    3. Insert all valid attrs in one `insert_all` with `on_conflict: :nothing`
       against the dedup index — overlapping exports are silently skipped.

  Returns `%{imported, skipped, errors, format}`.
  """

  import Ecto.Query

  NimbleCSV.define(__MODULE__.Parser, separator: ";", escape: "\"")
  NimbleCSV.define(__MODULE__.CommaParser, separator: ",", escape: "\"")

  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions.CategoryImport
  alias Finance.Transactions.ImportWriter
  alias __MODULE__.Parser

  @type error :: {pos_integer(), String.t()}
  @type format :: :dkb | :hibiscus | :moneymoney | :csv | :unknown
  @type result :: %{
          imported: non_neg_integer(),
          skipped: non_neg_integer(),
          errors: [error()],
          format: format()
        }

  @header_aliases %{
    "buchungsdatum" => :booking_date,
    "buchungstag" => :booking_date,
    "datum" => :booking_date,
    "date" => :booking_date,
    "wertstellung" => :value_date,
    "valuta" => :value_date,
    "value date" => :value_date,
    "status" => :status,
    "zahlungspflichtige*r" => :payer,
    "zahlungspflichtiger" => :payer,
    "zahlungspflichtige" => :payer,
    "payer" => :payer,
    "auftraggeber" => :payer,
    "zahlungsempfänger*in" => :payee,
    "zahlungsempfaenger*in" => :payee,
    "zahlungsempfänger" => :payee,
    "zahlungsempfaenger" => :payee,
    "payee" => :payee,
    "empfänger" => :payee,
    "empfaenger" => :payee,
    "name" => :name,
    "gegenkonto" => :name,
    "empfaenger_name" => :name,
    "empfaenger_name2" => :name,
    "verwendungszweck" => :purpose,
    "purpose" => :purpose,
    "zweck" => :purpose,
    "zweck1" => :purpose,
    "zweck2" => :purpose2,
    "zweck3" => :purpose2,
    "verwendungszweck 2" => :purpose2,
    "umsatztyp" => :transaction_type,
    "art der buchung" => :transaction_type,
    "art" => :transaction_type,
    "kategorie" => :category,
    "category" => :category,
    "iban" => :iban,
    "gegenkonto iban" => :iban,
    "empfaenger_konto" => :iban,
    "konto" => :iban,
    "account" => :iban,
    "bic" => :bic,
    "gegenkonto bic" => :bic,
    "empfaenger_blz" => :bic,
    "bank" => :bank,
    "betrag" => :amount,
    "betrag (€)" => :amount,
    "amount" => :amount,
    "umsatz" => :amount,
    "währung" => :currency,
    "waehrung" => :currency,
    "currency" => :currency,
    "gläubiger-id" => :creditor_id,
    "glaeubiger-id" => :creditor_id,
    "creditor id" => :creditor_id,
    "mandatsreferenz" => :mandate_reference,
    "kunden-/mandatsreferenz" => :mandate_reference,
    "mandateid" => :mandate_reference,
    "mandate reference" => :mandate_reference,
    "kundenreferenz" => :customer_reference,
    "customerref" => :customer_reference,
    "customer reference" => :customer_reference,
    "end-to-end id" => :end_to_end_reference,
    "endtoendid" => :end_to_end_reference,
    "endtoend reference" => :end_to_end_reference,
    "kommentar" => :notes,
    "notiz" => :notes,
    "comment" => :notes,
    "notes" => :notes,
    "originalbetrag" => :original_amount,
    "fremdwährungsbetrag" => :original_amount,
    "fremdwaehrungsbetrag" => :original_amount,
    "foreign currency amount" => :original_amount,
    "originalbetrag whrg" => :original_currency,
    "originalbetrag whr" => :original_currency,
    "originalbetrag währung" => :original_currency,
    "originalbetrag waehrung" => :original_currency,
    "originalbetragwaehrung" => :original_currency,
    "umrechnungskurs" => :exchange_rate,
    "verwendeter umrechnungskurs" => :exchange_rate,
    "verwendeterumrechnungskurs" => :exchange_rate,
    "devisenkurs" => :exchange_rate,
    "abrechnungskursinfw" => :exchange_rate,
    "abrechnungskurs in fw" => :exchange_rate,
    "wechselkurs" => :exchange_rate,
    "exchange rate" => :exchange_rate,
    "gebühren" => :charges,
    "gebuehren" => :charges,
    "charges" => :charges,
    "gebühren währung" => :charges_currency,
    "gebuehren waehrung" => :charges_currency,
    "kontonummer" => :own_account_number,
    "konto_accountno" => :own_account_number,
    "konto_routingno" => :own_blz,
    "konto_id" => :own_account_id,
    "name des eigenen kontos" => :own_account_name
  }

  @spec import(binary(), keyword()) :: result()
  def import(binary, opts \\ []) when is_binary(binary) do
    binary = binary |> strip_bom() |> ensure_utf8()

    case detect_format(binary) do
      :dkb ->
        import_dkb(binary, opts)

      {:mapped, line_index, delimiter, header} ->
        import_mapped(binary, opts, line_index, delimiter, header)

      :unknown ->
        %{
          imported: 0,
          skipped: 0,
          errors: [{1, "unbekanntes CSV-Format — Header nicht erkannt"}],
          format: :unknown
        }
    end
  end

  ## DKB

  defp import_dkb(binary, opts) do
    user_id = Keyword.fetch!(opts, :user_id)
    {data, dropped, account_iban} = drop_preamble(binary)
    account_id = Keyword.get(opts, :account_id) || account_id_for_iban(user_id, account_iban)
    index = data |> split_lines() |> hd() |> String.split(";") |> build_index()

    {valid_attrs, errors} =
      data
      |> Parser.parse_string(skip_headers: true)
      |> Enum.with_index(dropped + 2)
      |> Enum.reduce({[], []}, &collect_dkb_row(&1, index, &2))

    valid_attrs =
      valid_attrs
      |> Enum.reverse()
      |> Enum.map(&Map.put(&1, :account_id, account_id))
      |> Enum.map(&ImportWriter.put_account_currency(&1, account_id))

    errors = Enum.reverse(errors)
    {imported, skipped} = ImportWriter.bulk_insert(valid_attrs, user_id)
    ImportWriter.announce_import(user_id, imported)

    %{imported: imported, skipped: skipped, errors: errors, format: :dkb}
  end

  defp collect_dkb_row({row, line_number}, index, {valid, errors}) do
    with {:ok, attrs} <- row_to_attrs(row),
         attrs <- Map.merge(attrs, dkb_foreign_fields(row, index)),
         {:ok, attrs} <- validate_attrs(attrs) do
      {[attrs | valid], errors}
    else
      {:error, reason} -> {valid, [{line_number, reason} | errors]}
    end
  end

  ## Hibiscus / MoneyMoney

  defp import_mapped(binary, opts, line_index, delimiter, header) do
    user_id = Keyword.fetch!(opts, :user_id)
    account_id = Keyword.get(opts, :account_id)
    format = header_format(header)
    index = build_index(header)

    csv =
      binary
      |> split_lines()
      |> Enum.drop(line_index)
      |> Enum.join("\n")

    rows = parser(delimiter).parse_string(csv, skip_headers: true)

    {valid_attrs, errors} =
      rows
      |> Enum.with_index(line_index + 2)
      |> Enum.reduce({[], []}, &collect_mapped_row(&1, index, &2))

    valid_attrs =
      valid_attrs
      |> Enum.reverse()
      |> CategoryImport.apply_categories(user_id)
      |> Enum.map(&Map.put(&1, :account_id, account_id))
      |> Enum.map(&ImportWriter.put_account_currency(&1, account_id))

    errors = Enum.reverse(errors)
    {imported, skipped} = ImportWriter.bulk_insert(valid_attrs, user_id)
    ImportWriter.announce_import(user_id, imported)

    %{imported: imported, skipped: skipped, errors: errors, format: format}
  end

  defp collect_mapped_row({row, line_number}, index, {valid, errors}) do
    with {:ok, attrs} <- mapped_row_to_attrs(row, index),
         {:ok, attrs} <- validate_attrs(attrs) do
      {[attrs | valid], errors}
    else
      {:error, reason} -> {valid, [{line_number, reason} | errors]}
    end
  end

  defp mapped_row_to_attrs(row, index) do
    booking_date = field(row, index, :booking_date)
    value_date = field(row, index, :value_date) || booking_date
    amount = field(row, index, :amount)

    with {:ok, booking_date} <- parse_date(booking_date),
         {:ok, value_date} <- parse_date(value_date),
         {:ok, amount} <- parse_amount(amount) do
      name = blank_to_nil(field(row, index, :name))
      payer = blank_to_nil(field(row, index, :payer))
      payee = blank_to_nil(field(row, index, :payee))
      {payer, payee} = assign_counterparty(amount, name, payer, payee)

      purpose =
        join_purpose(field(row, index, :purpose), field(row, index, :purpose2))

      {:ok,
       %{
         booking_date: booking_date,
         value_date: value_date,
         status: blank_to_nil(field(row, index, :status)),
         payer: payer,
         payee: payee,
         purpose: purpose,
         transaction_type: blank_to_nil(field(row, index, :transaction_type)),
         iban: blank_to_nil(field(row, index, :iban)),
         amount: amount,
         creditor_id: blank_to_nil(field(row, index, :creditor_id)),
         mandate_reference: blank_to_nil(field(row, index, :mandate_reference)),
         customer_reference: blank_to_nil(field(row, index, :customer_reference)),
         end_to_end_reference: blank_to_nil(field(row, index, :end_to_end_reference)),
         currency: blank_to_nil(field(row, index, :currency)),
         original_amount: optional_amount(field(row, index, :original_amount)),
         original_currency: normalize_currency(field(row, index, :original_currency)),
         exchange_rate: optional_amount(field(row, index, :exchange_rate)),
         charges: optional_amount(field(row, index, :charges)),
         charges_currency: normalize_currency(field(row, index, :charges_currency)),
         notes: blank_to_nil(field(row, index, :notes)),
         category: blank_to_nil(field(row, index, :category))
       }}
    end
  end

  # Foreign-currency columns are optional; a malformed value is dropped rather
  # than failing the whole row, because the booked amount is what matters.
  defp optional_amount(value) do
    case ImportWriter.parse_amount(value) do
      {:ok, amount} -> amount
      _ -> nil
    end
  end

  defp normalize_currency(value) when is_binary(value) do
    value |> String.trim() |> String.upcase() |> blank_to_nil()
  end

  defp normalize_currency(_), do: nil

  defp assign_counterparty(%Decimal{} = amount, name, payer, payee) do
    cond do
      is_nil(payee) and is_nil(payer) and not is_nil(name) ->
        if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}

      is_nil(payee) and not is_nil(name) and Decimal.negative?(amount) ->
        {payer, name}

      is_nil(payer) and not is_nil(name) and not Decimal.negative?(amount) ->
        {name, payee}

      true ->
        {payer, payee}
    end
  end

  defp join_purpose(a, b) do
    a = blank_to_nil(a)
    b = blank_to_nil(b)

    cond do
      is_nil(a) -> b
      is_nil(b) -> a
      a == b -> a
      true -> a <> "\n" <> b
    end
  end

  defp field(row, index, key) do
    case Map.get(index, key) do
      nil -> nil
      position -> Enum.at(row, position)
    end
  end

  defp build_index(header) do
    header
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {name, position}, acc ->
      case Map.get(@header_aliases, normalize_header(name)) do
        nil -> acc
        key -> Map.put_new(acc, key, position)
      end
    end)
  end

  defp header_format(header) do
    normalized = Enum.map(header, &normalize_header/1)

    cond do
      Enum.any?(normalized, &(&1 in ["gegenkonto iban", "konto_accountno", "empfaenger_konto"])) ->
        :hibiscus

      Enum.any?(normalized, &(&1 in ["kategorie", "category"])) and
          Enum.any?(normalized, &(&1 in ["verwendungszweck", "purpose"])) ->
        :moneymoney

      true ->
        :csv
    end
  end

  ## Format detection

  defp detect_format(binary) do
    lines = split_lines(binary)

    if Enum.any?(lines, &dkb_header_row?/1) do
      :dkb
    else
      find_mapped_header(lines)
    end
  end

  defp find_mapped_header(lines) do
    lines
    |> Enum.with_index()
    |> Enum.find_value(:unknown, fn {line, index} ->
      delimiter = detect_delimiter(line)
      header = String.split(line, delimiter)
      keys = known_keys(header)

      if :booking_date in keys and :amount in keys and length(keys) >= 3 do
        {:mapped, index, delimiter, header}
      else
        nil
      end
    end)
  end

  defp known_keys(header) do
    header
    |> Enum.map(&normalize_header/1)
    |> Enum.map(&Map.get(@header_aliases, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp detect_delimiter(line) do
    semicolons = line |> String.graphemes() |> Enum.count(&(&1 == ";"))
    commas = line |> String.graphemes() |> Enum.count(&(&1 == ","))

    if semicolons >= commas and semicolons > 0, do: ";", else: ","
  end

  defp normalize_header(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.trim("\"")
    |> String.downcase()
    |> String.replace(~r/\s+/, " ")
  end

  defp parser(";"), do: Parser
  defp parser(_comma), do: __MODULE__.CommaParser

  defp split_lines(binary), do: String.split(binary, ["\r\n", "\n"])

  ## Shared pipeline

  defp validate_attrs(attrs) do
    changeset = Transaction.changeset(%Transaction{}, attrs)

    if changeset.valid? do
      {:ok, attrs}
    else
      {:error, format_changeset_errors(changeset)}
    end
  end

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other

  # Hibiscus may export ISO-8859-1; MoneyMoney and DKB use UTF-8.
  defp ensure_utf8(binary) do
    if String.valid?(binary) do
      binary
    else
      case :unicode.characters_to_binary(binary, :latin1, :utf8) do
        converted when is_binary(converted) -> converted
        _ -> binary
      end
    end
  end

  # DKB-style exports prefix the actual CSV with account-info lines and a blank
  # line. Skip everything until we hit the row that starts with "Buchungsdatum".
  defp drop_preamble(binary) do
    lines = split_lines(binary)

    case Enum.find_index(lines, &dkb_header_row?/1) do
      nil ->
        {binary, 0, nil}

      idx ->
        preamble = Enum.take(lines, idx)
        iban = extract_account_iban(preamble)
        {lines |> Enum.drop(idx) |> Enum.join("\n"), idx, iban}
    end
  end

  defp dkb_header_row?(line) do
    line
    |> String.trim_leading()
    |> String.trim_leading("\"")
    |> String.starts_with?("Buchungsdatum")
  end

  defp extract_account_iban(preamble_lines) do
    iban_pattern = ~r/\b[A-Z]{2}[0-9](?:[\s]?[A-Z0-9]){12,30}\b/

    Enum.find_value(preamble_lines, fn line ->
      case Regex.run(iban_pattern, line) do
        [match | _] -> match |> String.replace(~r/\s+/, "") |> String.upcase()
        _ -> nil
      end
    end)
  end

  defp account_id_for_iban(_user_id, nil), do: nil

  defp account_id_for_iban(user_id, iban) do
    Repo.one(
      from(a in Finance.Account,
        where: a.user_id == ^user_id and a.iban == ^iban,
        select: a.id,
        limit: 1
      )
    )
  end

  ## DKB row

  defp row_to_attrs([
         booking_date,
         value_date,
         status,
         payer,
         payee,
         purpose,
         transaction_type,
         iban,
         amount,
         creditor_id,
         mandate_reference,
         customer_reference | _rest
       ]) do
    with {:ok, booking_date} <- parse_date(booking_date),
         {:ok, value_date} <- parse_date(value_date),
         {:ok, amount} <- parse_amount(amount) do
      attrs = %{
        booking_date: booking_date,
        value_date: value_date,
        status: blank_to_nil(status),
        payer: blank_to_nil(payer),
        payee: blank_to_nil(payee),
        purpose: blank_to_nil(purpose),
        transaction_type: blank_to_nil(transaction_type),
        iban: blank_to_nil(iban),
        amount: amount,
        creditor_id: blank_to_nil(creditor_id),
        mandate_reference: blank_to_nil(mandate_reference),
        customer_reference: blank_to_nil(customer_reference)
      }

      {:ok, attrs}
    end
  end

  defp row_to_attrs(_row), do: {:error, "falsche Spaltenanzahl"}

  # The DKB base layout is positional; the foreign-currency columns are
  # optional (our export appends them after Kategorie), so they are read via
  # the header index when the file has them.
  defp dkb_foreign_fields(row, index) do
    %{
      currency: normalize_currency(field(row, index, :currency)),
      original_amount: optional_amount(field(row, index, :original_amount)),
      original_currency: normalize_currency(field(row, index, :original_currency)),
      exchange_rate: optional_amount(field(row, index, :exchange_rate)),
      charges: optional_amount(field(row, index, :charges)),
      charges_currency: normalize_currency(field(row, index, :charges_currency))
    }
  end

  ## Dates

  defp parse_date(value) do
    trimmed = String.trim(value || "")

    if trimmed == "" do
      {:ok, nil}
    else
      # Hibiscus/MoneyMoney exports normally contain dates only; tolerate a
      # trailing time or ISO datetime just in case.
      date_part = trimmed |> String.split([" ", "T"], parts: 2) |> hd()
      parts = String.split(date_part, [".", "-", "/"], trim: true)

      with {:ok, year, month, day} <- date_parts(parts),
           {:ok, date} <- Date.new(year, month, day) do
        {:ok, date}
      else
        _ -> {:error, "ungültiges Datum: #{inspect(trimmed)}"}
      end
    end
  end

  defp date_parts([year, month, day]) when byte_size(year) == 4 do
    with {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         {day, ""} <- Integer.parse(day) do
      {:ok, year, month, day}
    else
      _ -> :error
    end
  end

  defp date_parts([day, month, year]) do
    with {day, ""} <- Integer.parse(day),
         {month, ""} <- Integer.parse(month),
         {year, ""} <- Integer.parse(year) do
      {:ok, expand_two_digit_year(year), month, day}
    else
      _ -> :error
    end
  end

  defp date_parts(_parts), do: :error

  defp expand_two_digit_year(year) when year < 100, do: year + 2000
  defp expand_two_digit_year(year), do: year

  ## Amounts

  defp parse_amount(value) do
    trimmed = String.trim(value || "")

    if trimmed == "" do
      {:ok, nil}
    else
      cleaned =
        trimmed
        |> String.replace(~r/[^\d,.\-()]/, "")
        |> normalize_amount_sign()

      if not String.match?(cleaned, ~r/\d/) do
        {:error, "ungültiger Betrag: #{inspect(trimmed)}"}
      else
        result =
          cond do
            String.contains?(cleaned, ",") and String.contains?(cleaned, ".") ->
              split_mixed_amount(cleaned)

            String.contains?(cleaned, ",") ->
              cleaned |> String.replace(".", "") |> String.replace(",", ".") |> Decimal.parse()

            String.contains?(cleaned, ".") ->
              if Regex.match?(~r/^\d{1,3}(\.\d{3})+$/, cleaned) do
                cleaned |> String.replace(".", "") |> Decimal.parse()
              else
                Decimal.parse(cleaned)
              end

            true ->
              Decimal.parse(cleaned)
          end

        case result do
          {%Decimal{} = decimal, ""} -> {:ok, decimal}
          _ -> {:error, "ungültiger Betrag: #{inspect(trimmed)}"}
        end
      end
    end
  end

  defp normalize_amount_sign(value) do
    cond do
      String.starts_with?(value, "(") and String.ends_with?(value, ")") ->
        "-" <> String.slice(value, 1, max(String.length(value) - 2, 0))

      String.ends_with?(value, "-") ->
        "-" <> String.trim_trailing(value, "-")

      true ->
        value
    end
  end

  defp split_mixed_amount(value) do
    case Regex.run(~r/^(.*)[.,](\d+)$/, value) do
      [_, integer, decimals] ->
        integer = String.replace(integer, ~r/[.,]/, "")
        Decimal.parse(integer <> "." <> decimals)

      _ ->
        :error
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp format_changeset_errors(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {field, {msg, _opts}} -> "#{field}: #{msg}" end)
  end
end
