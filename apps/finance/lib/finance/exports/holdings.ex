defmodule Finance.Exports.Holdings do
  @moduledoc """
  Depot export: one row per holding across all depots, as CSV (German number
  format, `;`-separated like the transaction CSV) or .xlsx.

  Expects depots with `:holdings` preloaded (`Finance.Depots.list_depots/1`).
  """

  alias Finance.Exports.Xlsx
  alias Finance.Holding

  NimbleCSV.define(__MODULE__.Encoder, separator: ";", escape: "\"")

  @header [
    "Depot",
    "Name",
    "ISIN",
    "WKN",
    "Symbol",
    "Typ",
    "Markt",
    "Stück",
    "Nominal",
    "Währung",
    "Kaufkurs",
    "Kaufdatum",
    "Kurs",
    "Kurs vom",
    "Wert",
    "Wert (€)",
    "Gewinn",
    "Gewinn %"
  ]

  @doc "Renders all holdings of `depots` as CSV (header included)."
  @spec csv([Finance.Depot.t()]) :: binary()
  def csv(depots) do
    rows =
      for row <- rows(depots) do
        Enum.map(row, &csv_cell/1)
      end

    [@header | rows]
    |> __MODULE__.Encoder.dump_to_iodata()
    |> IO.iodata_to_binary()
  end

  @doc "Renders all holdings of `depots` as an .xlsx workbook."
  @spec xlsx([Finance.Depot.t()]) :: binary()
  def xlsx(depots), do: Xlsx.build("Depot", @header, rows(depots))

  defp rows(depots) do
    for depot <- depots, holding <- Enum.sort_by(depot.holdings, & &1.name) do
      [
        depot.name,
        holding.name,
        holding.isin,
        holding.wkn,
        holding.symbol,
        holding.type,
        holding.market,
        {:number, holding.quantity},
        holding.nominal,
        holding.currency,
        holding.purchase_price,
        holding.purchase_date,
        holding.current_price,
        holding.price_updated_at && DateTime.to_date(holding.price_updated_at),
        Holding.current_value(holding),
        Holding.current_value_eur(holding),
        Holding.profit(holding),
        holding |> Holding.profit_pct() |> round_pct()
      ]
    end
  end

  defp round_pct(nil), do: nil
  defp round_pct(%Decimal{} = pct), do: Decimal.round(pct, 2)

  defp csv_cell(nil), do: ""
  defp csv_cell(s) when is_binary(s), do: s
  defp csv_cell(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")
  defp csv_cell({:number, d}), do: d |> Decimal.normalize() |> german_decimal()
  defp csv_cell(%Decimal{} = d), do: d |> Decimal.round(2) |> german_decimal()

  defp german_decimal(d), do: d |> Decimal.to_string(:normal) |> String.replace(".", ",")
end
