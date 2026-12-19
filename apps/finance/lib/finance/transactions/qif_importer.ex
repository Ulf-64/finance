defmodule Finance.Transactions.QifImporter do
  @moduledoc """
  Imports QIF (Quicken Interchange Format) transaction files.

  Supported fields: `D` date, `T` amount, `P` payee, `M` memo/purpose,
  `N` reference. Records are separated by `^`.
  """

  alias Finance.Transactions.ImportWriter

  @spec import(binary(), keyword()) :: map()
  def import(binary, opts) when is_binary(binary) do
    binary = strip_bom(binary)
    lines = String.split(binary, ["\r\n", "\n"])

    {records, current} =
      Enum.reduce(lines, {[], %{}}, fn line, {records, current} ->
        cond do
          String.trim(line) == "^" ->
            {finish_record(records, current), %{}}

          String.starts_with?(line, "!") ->
            {records, current}

          true ->
            {records, put_field(current, line)}
        end
      end)

    records = finish_record(records, current) |> Enum.reverse()

    if records == [] do
      %{imported: 0, skipped: 0, errors: [{1, "keine QIF-Umsätze gefunden"}], format: :qif}
    else
      rows =
        records
        |> Enum.with_index(2)
        |> Enum.map(fn {record, line} -> {line, record_to_attrs(record)} end)

      ImportWriter.write(rows, opts) |> Map.put(:format, :qif)
    end
  end

  defp finish_record(records, current) when map_size(current) == 0, do: records
  defp finish_record(records, current), do: [current | records]

  defp put_field(current, <<code::binary-size(1), value::binary>>) do
    Map.put(current, code, value)
  end

  defp put_field(current, _line), do: current

  defp record_to_attrs(record) do
    with {:ok, date} <- parse_date(record["D"]),
         {:ok, amount} <- ImportWriter.parse_amount(record["T"]) do
      name = ImportWriter.blank_to_nil(record["P"])
      {payer, payee} = if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}

      {:ok,
       %{
         booking_date: date,
         value_date: date,
         amount: amount,
         payer: payer,
         payee: payee,
         purpose: ImportWriter.blank_to_nil(record["M"]),
         customer_reference: ImportWriter.blank_to_nil(record["N"]),
         external_id:
           ImportWriter.blank_to_nil(record["N"]) ||
             ImportWriter.stable_hash([date, amount, record["P"], record["M"]]),
         transaction_type: nil,
         status: nil,
         iban: nil,
         notes: nil
       }}
    end
  end

  defp parse_date(nil), do: {:error, "QIF-Datensatz ohne Datum"}

  defp parse_date(value) do
    date_part = value |> String.trim() |> String.split(" ", parts: 2) |> hd()
    parts = String.split(date_part, ["/", ".", "-", "'"], trim: true)

    with {:ok, year, month, day} <- date_parts(parts),
         {:ok, date} <- Date.new(year, month, day) do
      {:ok, date}
    else
      _ -> {:error, "ungültiges QIF-Datum: #{inspect(value)}"}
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

  # QIF is a US format: MM/DD/YYYY. A value > 12 in the first position is
  # treated as a European DD/MM export.
  defp date_parts([first, second, third]) do
    with {a, ""} <- Integer.parse(first),
         {b, ""} <- Integer.parse(second),
         {year, ""} <- Integer.parse(third) do
      year = if year < 100, do: year + 2000, else: year

      if a > 12 do
        {:ok, year, b, a}
      else
        {:ok, year, a, b}
      end
    else
      _ -> :error
    end
  end

  defp date_parts(_parts), do: :error

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
