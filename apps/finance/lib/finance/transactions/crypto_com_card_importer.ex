defmodule Finance.Transactions.CryptoComCardImporter do
  @moduledoc """
  Imports the transaction history of the Crypto.com Visa card, exported in the
  Crypto.com App (Card → More → Settings → Export Transaction History, CSV,
  file `card_transactions_record_…csv` or `karte_transactions_record_…csv`).

  Every row changes the card balance and becomes one booking:

    * negative amounts are card payments (`Kartenzahlung`, merchant as payee),
    * top-ups such as `EUR -> EUR`, `BTC -> EUR` or `EUR Deposit` are
      `Aufladung`,
    * other credits (e.g. `POS Signature Return International`) are
      `Erstattung`.

  The booking amount is the native amount (the card's currency); a purchase in
  a foreign currency keeps the original amount in the purpose. Timestamps are
  UTC and booked on the German calendar day.

  The export has no transaction id, so `external_id` is built from the
  timestamp and the amount: overlapping exports skip known bookings, while two
  equal purchases on the same day stay apart.

  The crypto wallet export shares the header but fills `Transaction Kind`;
  such rows are rejected, they are not card bookings.
  """

  NimbleCSV.define(__MODULE__.Parser, separator: ",", escape: "\"")

  alias Finance.Transactions.ImportWriter
  alias __MODULE__.Parser

  @time_zone "Europe/Berlin"

  @doc "Returns true when the CSV header is a Crypto.com App export."
  def crypto_com?(content) do
    header = content |> String.split(["\r\n", "\n"], parts: 2) |> hd()

    String.starts_with?(header, "Timestamp (UTC),Transaction Description,Currency,Amount") and
      String.contains?(header, "Native Amount")
  end

  @spec import(binary(), keyword()) :: ImportWriter.result()
  def import(binary, opts) do
    [header | rows] = binary |> strip_bom() |> Parser.parse_string(skip_headers: false)
    index = header |> Enum.with_index() |> Map.new()

    rows
    |> Enum.with_index(2)
    |> Enum.map(fn {row, line} -> {line, row_to_attrs(row, index)} end)
    |> ImportWriter.write(opts)
    |> Map.put(:format, :crypto_com_card)
  end

  defp row_to_attrs(row, index) do
    field = fn column ->
      case Map.fetch(index, column) do
        {:ok, position} -> row |> Enum.at(position) |> ImportWriter.blank_to_nil()
        :error -> nil
      end
    end

    if field.("Transaction Kind") do
      {:error,
       "keine Kartenbuchung (#{field.("Transaction Kind")}): nur Karten-Exporte werden unterstützt"}
    else
      with {:ok, timestamp} <- parse_timestamp(field.("Timestamp (UTC)")),
           {:ok, amount} <- parse_decimal(field.("Native Amount")) do
        description = field.("Transaction Description")
        type = type(description, amount)

        {:ok,
         %{
           booking_date: booking_date(timestamp),
           value_date: booking_date(timestamp),
           amount: amount,
           currency: field.("Native Currency"),
           payee: if(type == "Kartenzahlung", do: description),
           purpose: purpose(description, field),
           transaction_type: type,
           external_id:
             "crypto.com-card:#{NaiveDateTime.to_iso8601(timestamp)}:#{decimal(amount)}"
         }}
      end
    end
  end

  defp type(description, amount) do
    cond do
      Decimal.negative?(amount) -> "Kartenzahlung"
      top_up?(description) -> "Aufladung"
      true -> "Erstattung"
    end
  end

  defp top_up?(nil), do: false

  defp top_up?(description) do
    String.match?(description, ~r/^\S+ -> \S+$/) or String.ends_with?(description, "Deposit")
  end

  # The description plus what the native amount hides: the original amount of
  # a foreign-currency purchase or the crypto sold for a top-up.
  defp purpose(description, field) do
    currency = field.("Currency")
    to_currency = field.("To Currency")

    extra =
      cond do
        currency && currency != field.("Native Currency") ->
          "Originalbetrag #{field.("Amount")} #{currency}"

        to_currency && to_currency != currency ->
          "#{field.("To Amount")} #{to_currency}"

        true ->
          nil
      end

    [description, extra]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp booking_date(timestamp) do
    timestamp
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.shift_zone!(@time_zone, Tzdata.TimeZoneDatabase)
    |> DateTime.to_date()
  end

  defp parse_timestamp(value) do
    case NaiveDateTime.from_iso8601(value || "") do
      {:ok, timestamp} -> {:ok, timestamp}
      _error -> {:error, "ungültiger Zeitstempel: #{inspect(value)}"}
    end
  end

  defp parse_decimal(value) do
    case Decimal.parse(value || "") do
      {decimal, ""} -> {:ok, decimal}
      _error -> {:error, "ungültiger Betrag: #{inspect(value)}"}
    end
  end

  defp decimal(amount), do: amount |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp strip_bom("﻿" <> rest), do: rest
  defp strip_bom(other), do: other
end
