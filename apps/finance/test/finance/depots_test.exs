defmodule Finance.DepotsTest do
  use Finance.DataCase, async: false

  alias Finance.Depots
  alias Finance.DepotsFixtures
  alias Finance.FirstSeenPosition
  alias Finance.Holding

  describe "depot CRUD" do
    test "create requires a name", %{scope: scope} do
      assert {:error, changeset} = Depots.create_depot(scope, %{})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "create / update / delete", %{scope: scope} do
      assert {:ok, depot} = Depots.create_depot(scope, %{name: "Comdirect", bank: "Comdirect"})
      assert {:ok, depot} = Depots.update_depot(depot, %{name: "Comdirect Depot"})
      assert depot.name == "Comdirect Depot"
      assert {:ok, _} = Depots.delete_depot(depot)
      assert Depots.list_depots(scope) == []
    end

    test "deleting a depot cascades to its holdings", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      holding = DepotsFixtures.holding_fixture(depot)

      {:ok, _} = Depots.delete_depot(depot)
      assert_raise Ecto.NoResultsError, fn -> Depots.get_holding!(scope, holding.id) end
    end
  end

  describe "holding CRUD + current_value" do
    test "create requires a name", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      assert {:error, changeset} = Depots.create_holding(depot, %{})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "rejects an unknown type", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:error, changeset} =
               Depots.create_holding(depot, %{name: "X", type: "Krypto", quantity: "1"})

      assert "is invalid" in errors_on(changeset).type
    end

    test "current_value is nil without a price, else quantity × price", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      {:ok, holding} = Depots.create_holding(depot, %{name: "X", type: "Aktie", quantity: "3"})
      assert Holding.current_value(holding) == nil

      {:ok, priced} = Depots.update_holding(holding, %{current_price: "50.00"})
      assert Decimal.equal?(Holding.current_value(priced), Decimal.new("150.00"))
    end

    test "profit and profit_pct are computed from cost basis in the security's currency",
         %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      {:ok, holding} =
        Depots.create_holding(depot, %{
          name: "SAP SE",
          type: "Aktie",
          quantity: "10",
          currency: "USD",
          purchase_price: "100",
          current_price: "150"
        })

      assert Decimal.equal?(Holding.profit(holding), Decimal.new("500"))
      assert Decimal.equal?(Holding.profit_pct(holding), Decimal.new("50"))
    end

    test "profit is nil without a cost basis or a current price", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      {:ok, holding} =
        Depots.create_holding(depot, %{
          name: "X",
          type: "Aktie",
          quantity: "1",
          current_price: "50"
        })

      assert Holding.profit(holding) == nil
      assert Holding.profit_pct(holding) == nil

      {:ok, holding} = Depots.update_holding(holding, %{purchase_price: "40", current_price: nil})
      assert Holding.profit(holding) == nil
      assert Holding.profit_pct(holding) == nil
    end

    test "stores WKN, market, nominal and purchase date", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      {:ok, holding} =
        Depots.create_holding(depot, %{
          name: "Bund 2030",
          type: "Anleihe",
          quantity: "1",
          wkn: "a1b2c3",
          market: "XETRA",
          nominal: "10000",
          purchase_date: "2024-05-02"
        })

      assert holding.wkn == "A1B2C3"
      assert holding.market == "XETRA"
      assert Decimal.equal?(holding.nominal, Decimal.new("10000"))
      assert holding.purchase_date == ~D[2024-05-02]
    end

    test "rejects a negative nominal", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      assert {:error, changeset} =
               Depots.create_holding(depot, %{name: "X", type: "Anleihe", nominal: "-1"})

      assert %{nominal: [_msg]} = errors_on(changeset)
    end

    test "remembers the first day a depot held an ISIN across replaced holdings", %{
      scope: scope
    } do
      depot = DepotsFixtures.depot_fixture(scope)
      attrs = %{name: "World ETF", type: "ETF", isin: "IE00B4L5Y983", quantity: "1"}

      {:ok, holding} = Depots.create_holding(depot, attrs)
      assert [%FirstSeenPosition{first_seen_on: first}] = Repo.all(FirstSeenPosition)
      assert first == Date.utc_today()

      # A sync deletes and recreates the holding; the earlier day stays.
      Repo.update_all(FirstSeenPosition, set: [first_seen_on: ~D[2025-03-01]])
      {:ok, _} = Depots.delete_holding(holding)
      {:ok, _} = Depots.create_holding(depot, attrs)
      {:ok, _} = Depots.create_holding(depot, %{name: "No ISIN", type: "Aktie", quantity: "1"})

      assert [%FirstSeenPosition{first_seen_on: ~D[2025-03-01]}] = Repo.all(FirstSeenPosition)
    end
  end

  describe "reporting" do
    test "portfolio_total sums priced holdings, ignoring unpriced ones", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      DepotsFixtures.holding_fixture(depot, %{name: "A", quantity: "2", current_price: "100"})
      DepotsFixtures.holding_fixture(depot, %{name: "B", quantity: "1", current_price: "50"})
      # No price → contributes nothing.
      DepotsFixtures.holding_fixture(depot, %{name: "C", quantity: "5"})

      assert Decimal.equal?(Depots.portfolio_total(scope), Decimal.new("250"))
    end

    test "allocation groups holdings by asset class and sorts by value desc", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "Small",
        type: "Anleihe",
        quantity: "1",
        current_price: "10"
      })

      DepotsFixtures.holding_fixture(depot, %{
        name: "Big",
        type: "Aktie",
        quantity: "1",
        current_price: "90"
      })

      DepotsFixtures.holding_fixture(depot, %{
        name: "Also equity",
        type: "Aktie",
        quantity: "1",
        current_price: "10"
      })

      # Unpriced class contributes no slice.
      DepotsFixtures.holding_fixture(depot, %{name: "Unpriced", type: "ETF", quantity: "1"})

      assert [%{label: "Aktie", value: 100.0}, %{label: "Anleihe", value: 10.0}] =
               Depots.allocation(scope)
    end

    test "allocation values are in EUR, not native currency", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "EUR-Position",
        type: "Aktie",
        quantity: "1",
        current_price: "100",
        currency: "EUR"
      })

      DepotsFixtures.holding_fixture(depot, %{
        name: "USD-Position",
        type: "Anleihe",
        quantity: "1",
        current_price: "100",
        currency: "USD",
        fx_rate_eur: "0.9"
      })

      # Naively summed both would be 100; converted the dollar one is smaller,
      # which also settles the sort order.
      assert [
               %{label: "Aktie", value: 100.0},
               %{label: "Anleihe", value: 90.0}
             ] = Depots.allocation(scope)
    end

    test "fx_status reports the applied rates", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      DepotsFixtures.holding_fixture(depot, %{name: "EUR", current_price: "10", currency: "EUR"})

      assert %{rates: rates, unconverted: []} = Depots.fx_status(scope)
      # EUR needs no rate, so it isn't listed.
      assert rates == %{}

      DepotsFixtures.holding_fixture(depot, %{
        name: "USD",
        current_price: "10",
        currency: "USD",
        fx_rate_eur: "0.9"
      })

      assert %{rates: %{"USD" => rate}, unconverted: []} = Depots.fx_status(scope)
      assert Decimal.equal?(rate, Decimal.new("0.900000"))
    end

    test "fx_status flags a priced foreign position without a rate", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "USD ohne Kurs",
        quantity: "1",
        current_price: "100",
        currency: "USD"
      })

      assert %{unconverted: ["USD"]} = Depots.fx_status(scope)
      # Excluded rather than counted 1:1 — the total must not silently absorb it.
      assert Decimal.equal?(Depots.portfolio_total(scope), Decimal.new(0))
    end

    test "an unpriced foreign position is not flagged as unconverted", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      DepotsFixtures.holding_fixture(depot, %{name: "USD", currency: "USD"})

      assert %{unconverted: []} = Depots.fx_status(scope)
    end
  end

  describe "refresh_prices/0 (stubbed source)" do
    test "updates priced holdings and reports failures", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      ok = DepotsFixtures.holding_fixture(depot, %{name: "Good", symbol: "SAP.DE"})
      _fail = DepotsFixtures.holding_fixture(depot, %{name: "Bad", symbol: "FAIL"})
      # No symbol → not fetched at all.
      no_sym = DepotsFixtures.holding_fixture(depot, %{name: "NoSym", symbol: nil})

      assert %{updated: 1, errors: [{"Bad", :not_found}]} = Depots.refresh_prices(scope)

      reloaded = Depots.get_holding!(scope, ok.id)
      assert Decimal.equal?(reloaded.current_price, Decimal.new("100.0000"))
      assert reloaded.price_updated_at

      assert Depots.get_holding!(scope, no_sym.id).current_price == nil
    end
  end
end
