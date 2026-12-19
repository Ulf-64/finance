defmodule Finance.TradesTest do
  use Finance.DataCase, async: false

  alias Finance.AccountsFixtures
  alias Finance.Depots
  alias Finance.DepotsFixtures
  alias Finance.Trades

  defp trade_attrs(attrs \\ %{}) do
    Enum.into(attrs, %{
      isin: "DE0007164600",
      name: "SAP SE",
      asset_class: "share",
      side: "buy",
      quantity: "10",
      price: "120.50",
      currency: "EUR",
      fees: "1.00",
      fx_rate_eur: "1",
      executed_at: ~U[2026-03-02 09:15:00Z],
      source: "trade_republic",
      external_id: "tr-1"
    })
  end

  describe "upsert_trades/2" do
    test "stores trades with depot and normalised ISIN", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:ok, 1} = Trades.upsert_trades(depot, [trade_attrs(%{isin: " de0007164600 "})])

      assert [trade] = Trades.list_trades(scope)
      assert trade.depot_id == depot.id
      assert trade.isin == "DE0007164600"
      assert Decimal.equal?(trade.price, "120.50")
    end

    test "re-running the same import inserts nothing new", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      first = [trade_attrs(), trade_attrs(%{external_id: "tr-2", side: "sell", quantity: "4"})]

      assert {:ok, 2} = Trades.upsert_trades(depot, first)
      # A later sync delivers the known trades again plus one new trade.
      assert {:ok, 1} =
               Trades.upsert_trades(depot, first ++ [trade_attrs(%{external_id: "tr-3"})])

      assert length(Trades.list_trades(scope)) == 3
    end

    test "the same external id from another source is a different trade", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:ok, 2} =
               Trades.upsert_trades(depot, [trade_attrs(), trade_attrs(%{source: "comdirect"})])
    end

    test "one invalid trade inserts nothing", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:error, changeset} =
               Trades.upsert_trades(depot, [
                 trade_attrs(),
                 trade_attrs(%{external_id: "tr-2", quantity: "0"})
               ])

      assert "must be greater than 0" in errors_on(changeset).quantity
      assert Trades.list_trades(scope) == []
    end

    test "rejects unknown side, asset class and source", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:error, changeset} =
               Trades.upsert_trades(depot, [
                 trade_attrs(%{side: "short", asset_class: "crypto", source: "manual"})
               ])

      errors = errors_on(changeset)
      assert "is invalid" in errors.side
      assert "is invalid" in errors.asset_class
      assert "is invalid" in errors.source
    end

    test "deleting the depot deletes its trades", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      {:ok, 1} = Trades.upsert_trades(depot, [trade_attrs()])

      {:ok, _} = Depots.delete_depot(depot)
      assert Trades.list_trades(scope) == []
    end
  end

  describe "list_trades/2" do
    test "returns trades oldest first and filters by depot, ISIN and year", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      other_depot = DepotsFixtures.depot_fixture(scope, %{name: "Other"})

      {:ok, 3} =
        Trades.upsert_trades(depot, [
          trade_attrs(%{external_id: "late", executed_at: ~U[2026-06-01 10:00:00Z]}),
          trade_attrs(%{external_id: "early", executed_at: ~U[2025-12-31 23:59:59Z]}),
          trade_attrs(%{
            external_id: "etf",
            isin: "IE00B4L5Y983",
            asset_class: "fund",
            executed_at: ~U[2026-01-01 00:00:00Z]
          })
        ])

      {:ok, 1} = Trades.upsert_trades(other_depot, [trade_attrs(%{external_id: "other"})])

      ids = fn trades -> Enum.map(trades, & &1.external_id) end

      assert ids.(Trades.list_trades(scope, depot_id: depot.id)) == ["early", "etf", "late"]
      assert ids.(Trades.list_trades(scope, depot_id: depot.id, year: 2026)) == ["etf", "late"]
      assert ids.(Trades.list_trades(scope, isin: "ie00b4l5y983")) == ["etf"]
      assert length(Trades.list_trades(scope)) == 4
    end

    test "never returns another user's trades", %{scope: scope} do
      other_scope = AccountsFixtures.user_scope_fixture()
      other_depot = DepotsFixtures.depot_fixture(other_scope)
      {:ok, 1} = Trades.upsert_trades(other_depot, [trade_attrs()])

      assert Trades.list_trades(scope) == []
      assert Trades.list_trades(scope, depot_id: other_depot.id) == []
    end
  end
end
