defmodule FinTS.Mt940 do
  @moduledoc """
  Parser for MT940 statements (`HIKAZ`).

  The banks deliver the statement as ISO-8859-1 text in one or more `HIKAZ`
  segments. This module converts the `:61:` booking lines and the following
  `:86:` details into `FinTS.Transaction` structs, like `FinTS.Camt`.

  Exotic bank-specific `:86:` layouts are kept as raw purpose text. The
  common German `?nn` codes and the SEPA fields (`EREF`, `MREF`, `CRED`,
  `DEBT`, `SVWZ`) are parsed.
  """

  alias FinTS.Transaction

  @type transaction :: Transaction.t()

  @doc """
  Parses one MT940 block.

  `status` is `:booked` for booked entries (`HIKAZ` booked) and `:pending` for
  the pending block.
  """
  @spec parse(binary(), :booked | :pending) :: {:ok, [transaction()]}
  def parse(binary, status \\ :booked) when is_binary(binary) do
    lines =
      binary
      |> decode()
      |> String.split(["\r\n", "\n"])

    year = statement_year(lines) || Date.utc_today().year
    currency = statement_currency(lines) || "EUR"

    transactions =
      lines
      |> parse_records(year, currency)
      |> Enum.map(&record_to_transaction(&1, status))

    {:ok, transactions}
  end

  defp decode(binary) do
    case :unicode.characters_to_binary(binary, :latin1, :utf8) do
      converted when is_binary(converted) -> converted
      _other -> binary
    end
  end

  defp parse_records(lines, year, currency) do
    {records, current} =
      Enum.reduce(lines, {[], nil}, fn line, {records, current} ->
        cond do
          String.starts_with?(line, ":61:") ->
            {finish(records, current), parse_statement_line(line, year, currency)}

          String.starts_with?(line, ":86:") and not is_nil(current) ->
            {records, %{current | detail: [String.trim_leading(line, ":86:") | current.detail]}}

          String.starts_with?(line, ":") ->
            {finish(records, current), nil}

          not is_nil(current) and String.trim(line) != "" ->
            {records, %{current | detail: [line | current.detail]}}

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

    case Regex.run(~r/^(\d{6})(\d{4})?(RC|RD|C|D)([A-Z])?([0-9.,]+)(.*)$/, body) do
      [_, value_date, entry_date, credit_debit, _funds, amount, rest] ->
        build_record(value_date, entry_date, credit_debit, amount, rest, year, currency)

      _other ->
        parse_short_statement_line(body, year, currency)
    end
  end

  defp parse_short_statement_line(body, year, currency) do
    case Regex.run(~r/^(\d{4})(RC|RD|C|D)([A-Z])?([0-9.,]+)(.*)$/, body) do
      [_, date, credit_debit, _funds, amount, rest] ->
        build_record(date, nil, credit_debit, amount, rest, year, currency)

      _other ->
        nil
    end
  end

  defp build_record(value_date, entry_date, credit_debit, amount, rest, year, currency) do
    value_date = parse_mt_date(value_date, year)

    %{
      value_date: value_date,
      booking_date: parse_entry_date(entry_date, value_date, year),
      sign: if(credit_debit in ["D", "RC"], do: -1, else: 1),
      amount: amount,
      rest: rest,
      currency: currency,
      detail: []
    }
  end

  # The entry date has no year. It lies close to the value date, so take the
  # year that puts it nearest (31.12. value, 02.01. entry -> next year).
  defp parse_entry_date(entry_date, %Date{} = value_date, _year) do
    candidates =
      for year <- (value_date.year - 1)..(value_date.year + 1),
          date = parse_mt_date(entry_date, year),
          do: date

    Enum.min_by(candidates, &abs(Date.diff(&1, value_date)), fn -> nil end)
  end

  defp parse_entry_date(entry_date, nil, year), do: parse_mt_date(entry_date, year)

  defp parse_mt_date(nil, _year), do: nil

  defp parse_mt_date(value, year) do
    case String.length(value) do
      6 ->
        with {year_suffix, ""} <- Integer.parse(String.slice(value, 0, 2)),
             {month, ""} <- Integer.parse(String.slice(value, 2, 2)),
             {day, ""} <- Integer.parse(String.slice(value, 4, 2)),
             {:ok, date} <- Date.new(2000 + year_suffix, month, day) do
          date
        else
          _other -> nil
        end

      4 ->
        with {month, ""} <- Integer.parse(String.slice(value, 0, 2)),
             {day, ""} <- Integer.parse(String.slice(value, 2, 2)),
             {:ok, date} <- Date.new(year, month, day) do
          date
        else
          _other -> nil
        end

      _other ->
        nil
    end
  end

  defp statement_year(lines) do
    Enum.find_value(lines, fn line ->
      case Regex.run(~r/^:60[FM]:[CD](\d{2})/, line) do
        [_, year] -> 2000 + String.to_integer(year)
        _other -> nil
      end
    end)
  end

  defp statement_currency(lines) do
    Enum.find_value(lines, fn line ->
      case Regex.run(~r/^:60[FM]:[CD]\d{6}([A-Z]{3})/, line) do
        [_, currency] -> currency
        _other -> nil
      end
    end)
  end

  defp record_to_transaction(record, status) do
    raw_detail = record.detail |> Enum.reverse() |> Enum.join("\n")
    details = details(raw_detail)
    amount = record.amount |> parse_amount() |> apply_sign(record.sign)
    reference = bank_reference(record.rest)
    booking_date = record.booking_date || record.value_date || Date.utc_today()

    %Transaction{
      external_id: reference || stable_id(booking_date, amount, details.name, details.purpose),
      booking_date: booking_date,
      value_date: record.value_date,
      amount: Decimal.new(amount),
      currency: record.currency,
      payee: if(record.sign < 0, do: details.name),
      payer: if(record.sign > 0, do: details.name),
      iban: nil,
      purpose: details.purpose,
      transaction_type: transaction_type(record.rest),
      end_to_end_reference: details.end_to_end_reference,
      customer_reference: details.customer_reference || reference,
      status: status,
      raw: %{
        "source" => "mt940",
        "bank_reference" => reference,
        "line" => String.trim(record.rest)
      }
    }
  end

  defp details(text) do
    codes = detail_codes(text)

    purpose =
      codes
      |> Enum.filter(fn {code, _value} -> code in 20..29 or code in 60..63 end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.join("\n")
      |> blank_to_nil()

    name =
      codes
      |> Enum.filter(fn {code, _value} -> code in [32, 33] end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.join(" ")
      |> blank_to_nil()

    %{
      name: sepa_name(text) || name,
      purpose: sepa_value(text, "SVWZ") || purpose,
      end_to_end_reference: sepa_value(text, "EREF"),
      customer_reference: sepa_value(text, "MREF")
    }
  end

  defp detail_codes(text) do
    Regex.scan(~r/\?(\d{2})([^?]*)/s, text)
    |> Enum.map(fn [_, code, value] ->
      {String.to_integer(code),
       value |> String.replace("??", "?") |> strip_sepa_tags() |> String.trim()}
    end)
    |> Enum.reject(fn {_code, value} -> value == "" end)
  end

  defp strip_sepa_tags(text) do
    Regex.replace(~r/(?:EREF|MREF|CRED|DEBT|SVWZ|ABWA|ABWE)\+[^+?\r\n]*/, text, "")
  end

  defp sepa_name(text) do
    sepa_value(text, "CRED") || sepa_value(text, "DEBT")
  end

  defp sepa_value(text, tag) do
    case Regex.run(~r/#{tag}\+([^+?\r\n]*)/, text) do
      [_, value] -> blank_to_nil(String.trim(value))
      _other -> nil
    end
  end

  defp bank_reference(rest) do
    case Regex.run(~r{//(\S+)}, rest) do
      [_, reference] -> blank_to_nil(reference)
      _other -> nil
    end
  end

  defp transaction_type(rest) do
    case Regex.run(~r/^([A-Z]{3,4})/, rest) do
      [_, type] -> type
      _other -> nil
    end
  end

  defp stable_id(booking_date, amount, name, purpose) do
    key = "#{Date.to_iso8601(booking_date)}|#{amount}|#{name || ""}|#{purpose || ""}"

    "mt940:" <>
      (:crypto.hash(:sha256, key)
       |> Base.encode16(case: :lower)
       |> String.slice(0, 16))
  end

  defp parse_amount(text) do
    cleaned = String.replace(text, ~r/[^\d,.\-]/, "")

    normalized =
      cond do
        String.contains?(cleaned, ",") and String.contains?(cleaned, ".") ->
          if last_index(cleaned, ",") > last_index(cleaned, ".") do
            cleaned |> String.replace(".", "") |> String.replace(",", ".")
          else
            String.replace(cleaned, ",", "")
          end

        String.contains?(cleaned, ",") ->
          String.replace(cleaned, ",", ".")

        true ->
          cleaned
      end

    format_amount(normalized)
  end

  defp last_index(text, char) do
    case :binary.matches(text, char) do
      [] -> -1
      matches -> matches |> List.last() |> elem(0)
    end
  end

  defp format_amount(value) do
    if String.match?(value, ~r/\d/) do
      case String.split(value, ".", parts: 2) do
        [whole, fraction] ->
          fraction = fraction |> String.pad_trailing(2, "0") |> String.slice(0, 2)
          whole <> "." <> fraction

        [whole] ->
          whole <> ".00"

        _other ->
          "0.00"
      end
    else
      "0.00"
    end
  end

  defp apply_sign(amount, 1), do: amount

  defp apply_sign(amount, -1) do
    if String.starts_with?(amount, "-"), do: amount, else: "-" <> amount
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value
end
