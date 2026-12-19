defmodule Finance.Transactions.OfxImporter do
  @moduledoc """
  Imports OFX/QFX transaction files (OFX 1.x SGML and OFX 2.x XML).

  The parser is deliberately tolerant: banks do not agree on whether SGML tags
  are closed, so values are read up to the next `<` or line break.
  """

  alias Finance.Transactions.ImportWriter

  @stmt_regex ~r/<STMTTRN>(.*?)<\/STMTTRN>/is

  @spec import(binary(), keyword()) :: map()
  def import(binary, opts) when is_binary(binary) do
    blocks =
      @stmt_regex
      |> Regex.scan(binary)
      |> Enum.map(&Enum.at(&1, 1))

    if blocks == [] do
      %{imported: 0, skipped: 0, errors: [{1, "keine OFX-Umsätze gefunden"}], format: :ofx}
    else
      currency = tag(binary, "CURDEF") || tag(binary, "CURRENCY")

      rows =
        blocks
        |> Enum.with_index(2)
        |> Enum.map(fn {block, line} -> {line, block_to_attrs(block, currency)} end)

      ImportWriter.write(rows, opts) |> Map.put(:format, :ofx)
    end
  end

  defp block_to_attrs(block, default_currency) do
    with {:ok, amount} <- ImportWriter.parse_amount(tag(block, "TRNAMT")),
         {:ok, date} <- parse_date(tag(block, "DTPOSTED")) do
      name = ImportWriter.blank_to_nil(tag(block, "NAME")) || payee_name(block)
      {payer, payee} = if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}

      {:ok,
       %{
         booking_date: date,
         value_date: date,
         amount: amount,
         payer: payer,
         payee: payee,
         purpose: ImportWriter.blank_to_nil(tag(block, "MEMO")),
         transaction_type: ImportWriter.blank_to_nil(tag(block, "TRNTYPE")),
         currency: default_currency,
         external_id:
           ImportWriter.blank_to_nil(tag(block, "FITID")) ||
             ImportWriter.stable_hash([date, amount, name, tag(block, "MEMO")]),
         customer_reference: ImportWriter.blank_to_nil(tag(block, "REFNUM")),
         mandate_reference: nil,
         status: nil,
         iban: nil,
         notes: nil
       }}
    end
  end

  defp payee_name(block) do
    case Regex.run(~r/<PAYEE>.*?<NAME>([^<\r\n]*)/is, block) do
      [_, value] -> value |> String.trim() |> unescape()
      _ -> nil
    end
  end

  defp tag(block, name) do
    case Regex.run(~r/<#{name}>([^<\r\n]*)/i, block) do
      [_, value] -> value |> String.trim() |> unescape()
      _ -> nil
    end
  end

  defp parse_date(nil), do: {:error, "OFX-Umsatz ohne Datum"}

  defp parse_date(value) do
    case Regex.run(~r/^(\d{8})/, String.trim(value)) do
      [_, ymd] ->
        case Date.from_iso8601(
               "#{String.slice(ymd, 0, 4)}-#{String.slice(ymd, 4, 2)}-#{String.slice(ymd, 6, 2)}"
             ) do
          {:ok, date} -> {:ok, date}
          _ -> {:error, "ungültiges OFX-Datum: #{inspect(value)}"}
        end

      _ ->
        {:error, "ungültiges OFX-Datum: #{inspect(value)}"}
    end
  end

  defp unescape(value) do
    value
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
  end
end
