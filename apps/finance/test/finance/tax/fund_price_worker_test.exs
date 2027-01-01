defmodule Finance.Tax.FundPriceWorkerTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  alias Finance.DepotsFixtures
  alias Finance.Tax
  alias Finance.Tax.FundPriceWorker

  @isin "IE00B4L5Y983"

  test "fetches the missing year-end prices of every user with a depot", %{scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    DepotsFixtures.holding_fixture(depot, %{
      name: "World ETF",
      type: "ETF",
      isin: @isin,
      symbol: nil,
      purchase_date: ~D[2026-03-01]
    })

    Application.put_env(:finance, :price_stub_search, %{@isin => ["EUNL.DE"]})

    Application.put_env(:finance, :price_stub_history, %{
      "EUNL.DE" => %{
        currency: "EUR",
        closes: [{~D[2025-12-30], Decimal.new("100")}, {~D[2026-12-30], Decimal.new("110")}]
      }
    })

    on_exit(fn ->
      Application.delete_env(:finance, :price_stub_search)
      Application.delete_env(:finance, :price_stub_history)
    end)

    assert :ok = perform_job(FundPriceWorker, %{})
    assert map_size(Tax.fund_prices(scope)) == 2
  end
end
