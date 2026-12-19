defmodule Finance.Transactions.CamtImporter do
  @moduledoc """
  Imports camt.052/.053 XML bank statements.

  Reads the `Ntry` blocks and maps amount, direction, booking/value date,
  counterparty, IBAN, remittance information and SEPA references. Namespace
  prefixes (`ns2:`, `camt:`, …) are tolerated.
  """

  alias Finance.Transactions.ImportWriter

  def import(binary, opts) when is_binary(binary) do
    binary = strip_bom(binary)

    blocks =
      Regex.scan(~r/<(?:\w+:)?Ntry\b[^>]*>(.*?)<\/(?:\w+:)?Ntry>/is, binary)
      |> Enum.map(&Enum.at(&1, 1))

    if blocks == [] do
      %{imported: 0, skipped: 0, errors: [{1, "keine camt-Buchungen gefunden"}], format: :camt}
    else
      rows =
        blocks
        |> Enum.with_index(2)
        |> Enum.map(fn {block, line} -> {line, block_to_attrs(block)} end)

      ImportWriter.write(rows, opts) |> Map.put(:format, :camt)
    end
  end

  defp block_to_attrs(block) do
    with {:ok, amount} <- ImportWriter.parse_amount(text(block, "Amt")),
         {:ok, date} <- parse_date(block) do
      sign = if text(block, "CdtDbtInd") == "DBIT", do: -1, else: 1
      amount = Decimal.mult(amount, Decimal.new(sign))

      counterparty =
        if sign < 0 do
          text(block, "Cdtr") || text(block, "Dbtr")
        else
          text(block, "Dbtr") || text(block, "Cdtr")
        end

      iban =
        if sign < 0 do
          text(block, "CdtrAcct") || text(block, "DbtrAcct")
        else
          text(block, "DbtrAcct") || text(block, "CdtrAcct")
        end

      {payer, payee} =
        if sign < 0 do
          {nil, counterparty}
        else
          {counterparty, nil}
        end

      purpose =
        block
        |> all_text("Ustrd")
        |> Enum.join("\n")
        |> ImportWriter.blank_to_nil()

      status = if text(block, "Sts") == "PDNG", do: "PDNG", else: "BOOK"

      {:ok,
       %{
         booking_date: date,
         value_date: parse_optional_date(text(block, "ValDt")) || date,
         amount: amount,
         payer: payer,
         payee: payee,
         purpose: purpose,
         iban: iban,
         currency: currency(block),
         external_id:
           text(block, "AcctSvcrRef") || text(block, "EndToEndId") || text(block, "TxId") ||
             ImportWriter.stable_hash([date, amount, counterparty, purpose]),
         customer_reference: text(block, "AcctSvcrRef"),
         end_to_end_reference: text(block, "EndToEndId"),
         mandate_reference: text(block, "MndtId"),
         creditor_id: text(block, "CdtrSchmeId"),
         transaction_type: nil,
         status: status,
         notes: nil
       }}
    end
  end

  defp parse_date(block) do
    (text(block, "BookgDt") || text(block, "ValDt") || text(block, "NtryDtls"))
    |> parse_optional_date()
    |> case do
      nil -> {:error, "camt-Buchung ohne Datum"}
      date -> {:ok, date}
    end
  end

  defp parse_optional_date(nil), do: nil

  defp parse_optional_date(value) do
    value
    |> String.slice(0, 10)
    |> Date.from_iso8601()
    |> case do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp currency(block) do
    case Regex.run(~r/<(?:\w+:)?Amt\b[^>]*Ccy="([^"]+)"/i, block) do
      [_, currency] -> currency
      _ -> nil
    end
  end

  defp text(block, tag) do
    regex = ~r/<(?:\w+:)?#{tag}\b[^>]*>(.*?)<\/(?:\w+:)?#{tag}>/is

    case Regex.run(regex, block) do
      [_, value] -> value |> strip_tags() |> unescape()
      _ -> nil
    end
  end

  defp all_text(block, tag) do
    regex = ~r/<(?:\w+:)?#{tag}\b[^>]*>(.*?)<\/(?:\w+:)?#{tag}>/is

    regex
    |> Regex.scan(block)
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

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
