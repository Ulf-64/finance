defmodule Finance.Exports.HoldingsTest do
  use ExUnit.Case, async: true

  alias Finance.Exports.Holdings

  defp depots do
    [
      %Finance.Depot{
        name: "Comdirect",
        holdings: [
          %Finance.Holding{
            name: "SAP SE",
            isin: "DE0007164600",
            wkn: "716460",
            symbol: "SAP.DE",
            type: "Aktie",
            market: "XETRA",
            quantity: Decimal.new("10.5"),
            nominal: Decimal.new("10000"),
            currency: "USD",
            purchase_price: Decimal.new("120.00"),
            purchase_date: ~D[2024-05-02],
            current_price: Decimal.new("200.00"),
            price_updated_at: ~U[2026-11-11 17:30:00Z],
            fx_rate_eur: Decimal.new("0.9")
          }
        ]
      }
    ]
  end

  test "csv/1 renders one row per holding in German number format" do
    [header, row] = depots() |> Holdings.csv() |> String.split("\n", trim: true)

    assert header ==
             "Depot;Name;ISIN;WKN;Symbol;Typ;Markt;Stück;Nominal;Währung;Kaufkurs;Kaufdatum;Kurs;Kurs vom;Wert;Wert (€);Gewinn;Gewinn %"

    assert row ==
             "Comdirect;SAP SE;DE0007164600;716460;SAP.DE;Aktie;XETRA;10,5;10000,00;USD;120,00;02.05.2024;200,00;11.11.2026;2100,00;1890,00;840,00;66,67"
  end

  test "xlsx/1 builds a workbook with a Depot sheet" do
    {:ok, files} = depots() |> Holdings.xlsx() |> :zip.unzip([:memory])
    files = Map.new(files, fn {name, content} -> {to_string(name), content} end)

    assert files["xl/workbook.xml"] =~ ~s|<sheet name="Depot"|
    assert files["xl/worksheets/sheet1.xml"] =~ "DE0007164600"
  end
end
