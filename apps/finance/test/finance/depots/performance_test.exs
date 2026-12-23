defmodule Finance.Depots.PerformanceTest do
  # Not async: the price source stub reads its data from the app env.
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures
  import Finance.DepotsFixtures

  alias Finance.Depots
  alias Finance.Trades

  @from ~D[2026-01-01]
  @to ~D[2026-12-23]

  setup do
    on_exit(fn ->
      Application.delete_env(:finance, :price_stub_history)
      Application.delete_env(:finance, :price_stub_search)
    end)

    scope = user_scope_fixture()
    %{scope: scope, depot: depot_fixture(scope)}
  end

  defp prices(history, search \\ %{}) do
    Application.put_env(:finance, :price_stub_history, history)
    Application.put_env(:finance, :price_stub_search, search)
  end

  defp series(currency, closes) do
    %{
      currency: currency,
      closes: Enum.map(closes, fn {date, close} -> {date, Decimal.new(close)} end)
    }
  end

  # The S&P 500 gains 5 % in USD while the dollar gains against the euro.
  @benchmark %{
    "^GSPC" => %{
      currency: "USD",
      closes: [{~D[2025-12-31], Decimal.new("1000")}, {~D[2026-12-17], Decimal.new("1050")}]
    },
    "USDEUR=X" => %{
      currency: "EUR",
      closes: [{~D[2025-12-31], Decimal.new("0.85")}, {~D[2026-12-17], Decimal.new("0.90")}]
    }
  }

  defp share(
         closes \\ [{~D[2025-12-31], "100"}, {~D[2026-06-30], "105"}, {~D[2026-12-17], "110"}]
       ),
       do: series("EUR", closes)

  test "compares a held position with the benchmark in EUR", %{scope: scope, depot: depot} do
    holding_fixture(depot, %{symbol: nil, isin: "DE0000000001", current_price: "110"})
    prices(Map.put(@benchmark, "AAA.DE", share()), %{"DE0000000001" => ["AAA.DE"]})

    assert {:ok, report} = Depots.performance(scope, @from, @to, "^GSPC")

    # The last day with a close for every series.
    assert report.as_of == ~D[2026-12-17]
    assert Decimal.equal?(report.portfolio.return_pct, "10.00")
    assert Decimal.equal?(report.portfolio.start_value_eur, "1000")
    assert Decimal.equal?(report.portfolio.end_value_eur, "1100")
    # 1000 × 0.85 = 850 EUR → 1050 × 0.90 = 945 EUR.
    assert Decimal.equal?(report.benchmark.return_pct, "11.18")
    assert Decimal.equal?(report.benchmark.return_pct_local, "5.00")
    assert [%{symbol: "AAA.DE"}] = report.positions
    assert List.last(report.month_end).date == ~D[2026-12-17]
    assert length(report.month_end) == 12
  end

  test "a buy inside the period is a cash flow, not a gain", %{scope: scope, depot: depot} do
    holding_fixture(depot, %{
      symbol: nil,
      isin: "DE0000000001",
      quantity: "20",
      current_price: "110"
    })

    prices(Map.put(@benchmark, "AAA.DE", share()), %{"DE0000000001" => ["AAA.DE"]})

    {:ok, 1} =
      Trades.upsert_trades(depot, [
        %{
          isin: "DE0000000001",
          name: "SAP SE",
          asset_class: "share",
          side: "buy",
          quantity: "10",
          price: "105",
          currency: "EUR",
          fees: "0",
          fx_rate_eur: "1",
          source: "comdirect",
          external_id: "b1",
          executed_at: ~U[2026-06-30 10:00:00Z]
        }
      ])

    assert {:ok, report} = Depots.performance(scope, @from, @to, "^GSPC")

    # 10 units at the start; 2200 at the end; 1050 put in on day 180 of 350:
    # (2200 − 1000 − 1050) / (1000 + 1050 × 170/350) = 150 / 1510.
    assert Decimal.equal?(report.portfolio.start_value_eur, "1000")
    assert Decimal.equal?(report.portfolio.net_flows_eur, "1050")
    assert Decimal.equal?(report.portfolio.return_pct, "9.93")
  end

  test "finds the share class by name when the ISIN lookup has no history", %{
    scope: scope,
    depot: depot
  } do
    holding_fixture(depot, %{
      symbol: nil,
      name: "Nordea 1-Asia ex Japan Equity Actions Nom. BP-USD o.N.",
      isin: "LU0064675985",
      type: "Fonds",
      current_price: "44"
    })

    prices(
      Map.merge(@benchmark, %{
        # Listed only since last week.
        "STALE.F" => share([{~D[2026-12-15], "44"}, {~D[2026-12-17], "44"}]),
        "PLN.WA" => series("PLN", [{~D[2025-12-31], "150"}, {~D[2026-12-17], "180"}]),
        # Another share class at a different price.
        "OTHER.F" => share([{~D[2025-12-31], "25"}, {~D[2026-12-17], "30"}]),
        "GOOD.F" => share([{~D[2025-12-31], "36"}, {~D[2026-12-17], "43.9"}])
      }),
      %{
        "LU0064675985" => ["STALE.F"],
        "Nordea 1 Asia ex Japan" => ["PLN.WA", "OTHER.F", "GOOD.F"]
      }
    )

    assert {:ok, %{positions: [position], missing: []}} =
             Depots.performance(scope, @from, @to, "^GSPC")

    assert position.symbol == "GOOD.F"
  end

  test "prefers a listing of the ISIN in another currency over a name match", %{
    scope: scope,
    depot: depot
  } do
    holding_fixture(depot, %{
      symbol: nil,
      name: "Vanguard FTSE All-World U.ETF Registered Shares USD Dis.oN",
      isin: "IE00B3RBWM25",
      type: "ETF",
      current_price: "163"
    })

    prices(
      Map.merge(@benchmark, %{
        # 175 USD × 0.90 = 157.50 EUR.
        "VWRD.L" => series("USD", [{~D[2025-12-31], "160"}, {~D[2026-12-17], "175"}]),
        # The accumulating share class, close enough in price to pass the check.
        "VWCE.DE" => share([{~D[2025-12-31], "140"}, {~D[2026-12-17], "158"}])
      }),
      %{
        "IE00B3RBWM25" => ["VWRD.L"],
        "Vanguard FTSE All World U.ETF" => ["VWCE.DE"]
      }
    )

    assert {:ok, %{positions: [position]}} = Depots.performance(scope, @from, @to, "^GSPC")
    assert position.symbol == "VWRD.L"
  end

  test "lists positions without a price history as missing", %{scope: scope, depot: depot} do
    holding_fixture(depot, %{symbol: nil, isin: "DE0000000001", current_price: "110"})

    holding_fixture(depot, %{
      symbol: nil,
      name: "Petrel",
      isin: "IE0001340177",
      current_price: "1"
    })

    prices(Map.put(@benchmark, "AAA.DE", share()), %{"DE0000000001" => ["AAA.DE"]})

    assert {:ok, report} = Depots.performance(scope, @from, @to, "^GSPC")
    assert [%{name: "Petrel", isin: "IE0001340177"}] = report.missing
  end

  test "errors without benchmark data or without any priced position", %{
    scope: scope,
    depot: depot
  } do
    holding_fixture(depot, %{symbol: nil, isin: "DE0000000001", current_price: "110"})
    prices(@benchmark)

    assert {:error, {:benchmark, :not_found}} = Depots.performance(scope, @from, @to, "^NOPE")
    assert {:error, :no_prices} = Depots.performance(scope, @from, @to, "^GSPC")
  end
end
