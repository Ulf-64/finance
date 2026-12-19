defmodule FinanceWeb.DashboardAllowanceLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.DepotsFixtures
  alias Finance.Trades

  setup :register_and_log_in_user

  test "no allowance card without depots", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    refute has_element?(view, "#dashboard-allowance")
  end

  test "shows the allowance of this year and warns about a depot over its order",
       %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect"})
    {:ok, _} = Finance.Tax.update_exemption_orders(scope, %{depot.id => "100"})
    year = Date.utc_today().year
    {:ok, bought_at} = DateTime.new(Date.new!(year, 1, 1), ~T[10:00:00])
    {:ok, sold_at} = DateTime.new(Date.new!(year, 1, 1), ~T[11:00:00])

    base = %{
      isin: "DE0007164600",
      name: "SAP SE",
      asset_class: "share",
      quantity: "10",
      currency: "EUR",
      fees: "0",
      fx_rate_eur: "1",
      source: "comdirect"
    }

    {:ok, 2} =
      Trades.upsert_trades(depot, [
        Map.merge(base, %{external_id: "b", side: "buy", price: "100", executed_at: bought_at}),
        Map.merge(base, %{external_id: "s", side: "sell", price: "130", executed_at: sold_at})
      ])

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert view |> element("#dashboard-allowance") |> render() =~ "300,00"
    assert has_element?(view, "#dashboard-alerts", "über dem Freistellungsauftrag")
  end
end
