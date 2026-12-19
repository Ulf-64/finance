defmodule Finance.Transactions.CsvExporter do
  @moduledoc """
  Renders a list of `Finance.Transaction` structs as a DKB-compatible CSV
  binary. Output is semicolon-separated, dates as `DD.MM.YYYY`, amounts in
  German format with `,` as the decimal mark (no thousands separator —
  optional in DKB exports and avoids a re-import quoting tangle).

  Layout matches the `CsvImporter` header exactly so the result round-trips
  through re-import, **plus one additional column `Kategorie`** carrying the
  resolved group name. The importer ignores extra trailing columns (it
  pattern-matches on the leading 12), so the round-trip is non-destructive.

  Transactions must come with `:group` preloaded — `Transactions.list_transactions/1`
  already does this.
  """

  NimbleCSV.define(__MODULE__.Encoder, separator: ";", escape: "\"")

  @header [
    "Buchungsdatum",
    "Wertstellung",
    "Status",
    "Zahlungspflichtige*r",
    "Zahlungsempfänger*in",
    "Verwendungszweck",
    "Umsatztyp",
    "IBAN",
    "Betrag (€)",
    "Gläubiger-ID",
    "Mandatsreferenz",
    "Kundenreferenz",
    "Kategorie",
    "Originalbetrag",
    "Originalbetrag Währung",
    "Umrechnungskurs",
    "Gebühren",
    "Gebühren Währung"
  ]

  @doc "Column header shared with the XLSX export."
  @spec header() :: [String.t()]
  def header, do: @header

  @doc """
  Renders `transactions` as a CSV binary. Returns `""` for an empty list with
  no header — callers that want a header-only export should special-case.
  Returning bytes (not iodata) keeps the controller layer simple.
  """
  @spec export([Finance.Transaction.t()]) :: binary()
  def export([]), do: ""

  def export(transactions) when is_list(transactions) do
    rows = Enum.map(transactions, &row/1)

    [@header | rows]
    |> __MODULE__.Encoder.dump_to_iodata()
    |> IO.iodata_to_binary()
  end

  defp row(t) do
    [
      format_date(t.booking_date),
      format_date(t.value_date),
      blank(t.status),
      blank(t.payer),
      blank(t.payee),
      blank(t.purpose),
      blank(t.transaction_type),
      blank(t.iban),
      format_amount(t.amount),
      blank(t.creditor_id),
      blank(t.mandate_reference),
      blank(t.customer_reference),
      category(t),
      format_amount(t.original_amount),
      blank(t.original_currency),
      format_rate(t.exchange_rate),
      format_amount(t.charges),
      blank(t.charges_currency)
    ]
  end

  defp blank(nil), do: ""
  defp blank(s) when is_binary(s), do: s

  defp format_date(nil), do: ""
  defp format_date(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")

  # German decimal: "." → no thousands separator (optional in DKB),
  # "," as decimal mark. Schema has scale: 2, so to_string always yields
  # two decimal places.
  defp format_amount(nil), do: ""

  defp format_amount(%Decimal{} = d) do
    d
    |> Decimal.to_string(:normal)
    |> String.replace(".", ",")
  end

  defp format_rate(nil), do: ""

  defp format_rate(%Decimal{} = d) do
    d
    |> Decimal.to_string(:normal)
    |> String.replace(".", ",")
  end

  defp category(%{group: %{name: name}}) when is_binary(name), do: name
  defp category(_), do: ""
end
