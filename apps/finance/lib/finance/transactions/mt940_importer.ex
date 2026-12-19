defmodule Finance.Transactions.Mt940Importer do
  @moduledoc """
  Imports MT940 (SWIFT) statement files.

  Reads the `:61:` statement lines and the following `:86:` purpose/name
  fields. This covers the common German bank export; exotic bank-specific
  `:86:` layouts are kept as raw purpose text.
  """

  alias Finance.Transaction
  alias Finance.Transactions.ImportWriter

  @spec import(binary(), keyword()) :: map()
  def import(binary, opts) when is_binary(binary) do
    lines = binary |> strip_bom() |> String.split(["\r\n", "\n"])
    year = statement_year(lines) || Date.utc_today().year
    currency = statement_currency(lines)
    records = parse_records(lines, year, currency)

    if records == [] do
      %{imported: 0, skipped: 0, errors: [{1, "keine MT940-Umsätze gefunden"}], format: :mt940}
    else
      account_id = Keyword.get(opts, :account_id)

      rows =
        records
        |> Enum.with_index(2)
        |> Enum.map(fn {record, line} ->
          attrs =
            case record_to_attrs(record) do
              {:ok, attrs} -> {:ok, ImportWriter.put_account_currency(attrs, account_id)}
              error -> error
            end

          {line, attrs}
        end)

      ImportWriter.write(rows, opts) |> Map.put(:format, :mt940)
    end
  end

  defp parse_records(lines, year, currency) do
    {records, current} =
      Enum.reduce(lines, {[], nil}, fn line, {records, current} ->
        cond do
          String.starts_with?(line, ":61:") ->
            {finish(records, current), parse_statement_line(line, year, currency)}

          String.starts_with?(line, ":86:") and not is_nil(current) ->
            {records, %{current | purpose: [String.trim_leading(line, ":86:") | current.purpose]}}

          String.starts_with?(line, ":") ->
            {finish(records, current), nil}

          not is_nil(current) and String.trim(line) != "" ->
            {records, %{current | purpose: [line | current.purpose]}}

          true ->
            {records, current}
        end
      end)

    finish(records, current) |> Enum.reverse()
  end

  defp finish(records, nil), do: records
  defp finish(records, current), do: [current | records]

  defp parse_statement_line(line, year, currency) do
    body = String.trim_leading(line, ":61:")

    case Regex.run(~r/^(\d{6})(\d{4})?(RC|RD|C|D)([A-Z])?([0-9.,]+)(.*)$/, body) ||
           Regex.run(~r/^(\d{4})(RC|RD|C|D)([A-Z])?([0-9.,]+)(.*)$/, body) do
      [_, date, dc, _funds, amount, rest] ->
        %{
          date: parse_mt_date(date, year),
          booking_date: parse_mt_date(date, year),
          sign: if(dc in ["D", "RC"], do: -1, else: 1),
          amount: amount,
          rest: rest,
          purpose: [],
          currency: currency
        }

      [_, date, booking_date, dc, _funds, amount, rest] ->
        %{
          date: parse_mt_date(date, year),
          booking_date: parse_mt_date(booking_date, year),
          sign: if(dc in ["D", "RC"], do: -1, else: 1),
          amount: amount,
          rest: rest,
          purpose: [],
          currency: currency
        }

      _ ->
        nil
    end
  end

  defp parse_mt_date(value, year) do
    case String.length(value) do
      6 ->
        with {yy, ""} <- Integer.parse(String.slice(value, 0, 2)),
             {month, ""} <- Integer.parse(String.slice(value, 2, 2)),
             {day, ""} <- Integer.parse(String.slice(value, 4, 2)),
             {:ok, date} <- Date.new(2000 + yy, month, day) do
          date
        else
          _ -> nil
        end

      4 ->
        with {month, ""} <- Integer.parse(String.slice(value, 0, 2)),
             {day, ""} <- Integer.parse(String.slice(value, 2, 2)),
             {:ok, date} <- Date.new(year, month, day) do
          date
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp statement_year(lines) do
    Enum.find_value(lines, fn line ->
      case Regex.run(~r/^:60[FM]:[CD](\d{2})/, line) do
        [_, yy] -> 2000 + String.to_integer(yy)
        _ -> nil
      end
    end)
  end

  defp statement_currency(lines) do
    Enum.find_value(lines, fn line ->
      case Regex.run(~r/^:60[FM]:[CD]\d{6}([A-Z]{3})/, line) do
        [_, currency] -> currency
        _ -> nil
      end
    end)
  end

  defp record_to_attrs(record) do
    with {:ok, amount} <- ImportWriter.parse_amount(record.amount) do
      amount = Decimal.mult(amount, Decimal.new(record.sign))

      raw_purpose =
        record.purpose
        |> Enum.reverse()
        |> Enum.join("\n")

      {name, purpose} = decode_86(raw_purpose)
      foreign = foreign_fields(raw_purpose)
      purpose = purpose_with_fx(purpose, amount, foreign)
      {payer, payee} = if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}
      reference = bank_reference(record.rest) || transaction_type(record.rest)

      {:ok,
       %{
         booking_date: record.booking_date || record.date,
         value_date: record.date,
         amount: amount,
         payer: payer,
         payee: payee,
         purpose: purpose,
         currency: record.currency,
         original_amount: foreign.original_amount,
         original_currency: foreign.original_currency,
         exchange_rate: foreign.exchange_rate,
         charges: foreign.charges,
         charges_currency: foreign.charges_currency,
         original_eur_amount: foreign.original_eur_amount,
         compensation_amount: foreign.compensation_amount,
         compensation_currency: foreign.compensation_currency,
         external_id:
           reference ||
             ImportWriter.stable_hash([record.date, amount, name, purpose]),
         customer_reference: bank_reference(record.rest),
         transaction_type: transaction_type(record.rest),
         status: "BOOK",
         iban: nil,
         notes: nil
       }}
    end
  end

  defp decode_86(text) do
    segments =
      Regex.scan(~r/\?(\d{2})([^?]*)/s, text)
      |> Enum.map(fn [_, code, value] ->
        {String.to_integer(code), value |> String.replace("??", "?") |> String.trim()}
      end)
      |> Enum.reject(fn {_code, value} -> value == "" end)

    purpose =
      segments
      |> Enum.filter(fn {code, _} -> code in 20..29 or code in 60..63 end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.join("\n")
      |> ImportWriter.blank_to_nil()

    name =
      segments
      |> Enum.filter(fn {code, _} -> code in [32, 33] end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.join(" ")
      |> ImportWriter.blank_to_nil()

    if purpose == nil and name == nil do
      {nil, ImportWriter.blank_to_nil(strip_foreign_fields(text))}
    else
      {name, purpose && strip_foreign_fields(purpose)}
    end
  end

  # Foreign-currency side of the booking (SPECIFICATION.md §6.11.2). Banks put
  # these SWIFT markers into field 86, either slash-delimited
  # (`OCMT/USD100,00/`) or SEPA-code style (`OAMT+EUR90,00+`).
  #
  #   OCMT — original amount in its own currency
  #   EXCH — exchange rate
  #   CHGS — charges
  #   OAMT — original amount in EUR
  #   COAM — compensation amount
  defp foreign_fields(text) do
    original = tag_amount(text, "OCMT")
    charges = tag_amount(text, "CHGS")
    original_eur = tag_amount(text, "OAMT")
    compensation = tag_amount(text, "COAM")

    %{
      original_amount: original && original.amount,
      original_currency: original && original.currency,
      exchange_rate: tag_rate(text, "EXCH"),
      charges: charges && charges.amount,
      charges_currency: charges && charges.currency,
      original_eur_amount: original_eur && original_eur.amount,
      compensation_amount: compensation && compensation.amount,
      compensation_currency: compensation && compensation.currency
    }
  end

  defp tag_amount(text, tag) do
    pattern =
      ~r"(?<![A-Za-z])#{tag}[/+]?(?:([A-Z]{3}))?(-?\d+(?:[.,]\d+)?)(?=[/+]|\z)"

    case Regex.run(pattern, text) do
      [_, currency, amount] ->
        case ImportWriter.parse_amount(amount) do
          {:ok, amount} -> %{currency: ImportWriter.blank_to_nil(currency), amount: amount}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp tag_rate(text, tag) do
    pattern = ~r"(?<![A-Za-z])#{tag}[/+]?(-?\d+(?:[.,]\d+)?)(?=[/+]|\z)"

    case Regex.run(pattern, text) do
      [_, rate] ->
        case ImportWriter.parse_amount(rate) do
          {:ok, rate} -> rate
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp strip_foreign_fields(text) do
    Regex.replace(
      ~r"(?<![A-Za-z])(?:OCMT|CHGS|OAMT|COAM|EXCH)[/+]?(?:[A-Z]{3})?-?\d+(?:[.,]\d+)?[/+]?",
      text,
      ""
    )
    |> String.trim()
  end

  # The readable note the spec asks for: "Originalbetrag: …, Wechselkurs: …".
  # `Transaction.fx_note/1` owns the conditions (no note for equal amounts,
  # no rate for 0/1/−1).
  defp purpose_with_fx(purpose, amount, foreign) do
    note =
      Transaction.fx_note(%{
        amount: amount,
        original_amount: foreign.original_amount,
        original_currency: foreign.original_currency,
        exchange_rate: foreign.exchange_rate
      })

    case {purpose, note} do
      {nil, nil} -> nil
      {purpose, nil} -> purpose
      {nil, note} -> note
      {purpose, note} -> purpose <> ", " <> note
    end
  end

  defp bank_reference(rest) do
    case Regex.run(~r{//([^/\s]+)}, rest) do
      [_, reference] -> ImportWriter.blank_to_nil(reference)
      _ -> nil
    end
  end

  defp transaction_type(rest) do
    case Regex.run(~r/^([A-Z]{3,4})/, rest) do
      [_, type] -> type
      _ -> nil
    end
  end

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
