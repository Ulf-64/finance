defmodule Finance.TaxTest do
  use Finance.DataCase, async: false

  alias Finance.AccountsFixtures
  alias Finance.Tax

  test "stores one fund class per ISIN and replaces an earlier choice", %{scope: scope} do
    assert {:ok, _} = Tax.put_fund_class(scope, "ie00b4l5y983", "equity")
    assert {:ok, _} = Tax.put_fund_class(scope, "IE00B4L5Y983", "mixed")

    assert Tax.fund_classes(scope) == %{"IE00B4L5Y983" => "mixed"}
  end

  test "rejects an unknown class", %{scope: scope} do
    assert {:error, changeset} = Tax.put_fund_class(scope, "IE00B4L5Y983", "bond")
    assert "is invalid" in errors_on(changeset).fund_class
  end

  test "fund classes are per user", %{scope: scope} do
    other = AccountsFixtures.user_scope_fixture()
    {:ok, _} = Tax.put_fund_class(other, "IE00B4L5Y983", "none")

    assert Tax.fund_classes(scope) == %{}
  end

  describe "allowance_status/2" do
    alias Finance.Depots
    alias Finance.DepotsFixtures
    alias Finance.Trades

    defp trade(attrs) do
      Enum.into(attrs, %{
        isin: "DE0007164600",
        name: "SAP SE",
        asset_class: "share",
        side: "buy",
        quantity: "10",
        price: "100",
        currency: "EUR",
        fees: "0",
        fx_rate_eur: "1",
        source: "comdirect",
        executed_at: ~U[2026-01-10 10:00:00Z]
      })
    end

    test "sums the year and compares each depot with its Freistellungsauftrag", %{scope: scope} do
      comdirect = DepotsFixtures.depot_fixture(scope, %{name: "comdirect"})
      tr = DepotsFixtures.depot_fixture(scope, %{name: "Trade Republic"})
      _idle = DepotsFixtures.depot_fixture(scope, %{name: "Idle"})
      {:ok, _} = Tax.update_exemption_orders(scope, %{comdirect.id => "300", tr.id => "700"})

      # comdirect: +500, Trade Republic: +200.
      {:ok, 2} =
        Trades.upsert_trades(comdirect, [
          trade(external_id: "b"),
          trade(
            external_id: "s",
            side: "sell",
            price: "150",
            executed_at: ~U[2026-03-01 10:00:00Z]
          )
        ])

      {:ok, 2} =
        Trades.upsert_trades(tr, [
          trade(external_id: "b"),
          trade(
            external_id: "s",
            side: "sell",
            price: "120",
            executed_at: ~U[2026-03-01 10:00:00Z]
          )
        ])

      status = Tax.allowance_status(scope, 2026)

      assert Decimal.equal?(status.used, "700")
      assert Decimal.equal?(status.left, "300")
      assert length(status.depots) == 2
      c = Enum.find(status.depots, &(&1.depot.name == "comdirect"))
      t = Enum.find(status.depots, &(&1.depot.name == "Trade Republic"))

      assert Decimal.equal?(c.income, "500")
      assert c.over?
      refute t.over?
      assert Depots.list_depots(scope) |> length() == 3
    end
  end

  describe "capital incomes" do
    alias Finance.Accounts
    alias Finance.CapitalIncomes
    alias Finance.DepotsFixtures
    alias Finance.TransactionsFixtures

    defp interest(attrs) do
      Enum.into(attrs, %{
        kind: "interest",
        name: "Zinsen",
        received_on: ~D[2026-06-30],
        gross_eur: "400",
        tax_withheld_eur: "0",
        source: "trade_republic"
      })
    end

    test "interest counts against its depot's Freistellungsauftrag", %{scope: scope} do
      tr = DepotsFixtures.depot_fixture(scope, %{name: "Trade Republic"})
      {:ok, _} = Tax.update_exemption_orders(scope, %{tr.id => "300"})

      {:ok, 2} =
        CapitalIncomes.upsert_incomes(tr, [
          interest(external_id: "i1"),
          interest(external_id: "i2", received_on: ~D[2025-06-30])
        ])

      status = Tax.allowance_status(scope, 2026)

      assert Decimal.equal?(status.used, "400")
      assert [%{depot: %{id: id}, income: income, over?: true}] = status.depots
      assert id == tr.id
      assert Decimal.equal?(income, "400")
    end

    test "the year report lists the year's incomes and their years", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      {:ok, 2} =
        CapitalIncomes.upsert_incomes(depot, [
          interest(external_id: "i1"),
          interest(external_id: "i2", received_on: ~D[2025-06-30], gross_eur: "50")
        ])

      report = Tax.year_report(scope, 2025)

      assert report.years == [2026, 2025]
      assert [%{external_id: "i2"}] = report.incomes
      assert Decimal.equal?(report.estimate.other.income, "50")
    end

    test "account bookings count, also against the depot of the same bank", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect Depot", bank: "comdirect"})
      {:ok, _} = Tax.update_exemption_orders(scope, %{depot.id => "50"})

      {:ok, account} =
        Accounts.create_account(scope, %{"name" => "comdirect Giro", "bank" => "comdirect"})

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-06-15],
        amount: "100.00",
        payer: "SAP SE",
        purpose: "Dividende DE0007164600"
      })

      assert {:ok, 1} = CapitalIncomes.sync(scope)

      report = Tax.year_report(scope, 2026)

      assert [%{kind: "dividend", account: %{id: account_id}}] = report.incomes
      assert account_id == account.id
      assert Decimal.equal?(report.estimate.other.income, "100")

      status = Tax.allowance_status(scope, 2026)

      assert Decimal.equal?(status.used, "100")

      assert [%{depot: %{id: depot_id}, income: income, over?: true}] = status.depots
      assert depot_id == depot.id
      assert Decimal.equal?(income, "100")
    end

    test "reading the report and simulating a sale store no incomes", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect", bank: "comdirect"})

      holding =
        DepotsFixtures.holding_fixture(depot, %{
          isin: "DE0007164600",
          quantity: "10",
          current_price: "150",
          purchase_price: "80"
        })

      {:ok, account} =
        Accounts.create_account(scope, %{"name" => "comdirect Giro", "bank" => "comdirect"})

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: Date.new!(Date.utc_today().year, 6, 15),
        amount: "100.00",
        payer: "SAP SE",
        purpose: "Dividende DE0007164600"
      })

      Tax.year_report(scope, Date.utc_today().year)
      Tax.allowance_status(scope, Date.utc_today().year)
      assert {:ok, _sim} = Tax.simulate_sale(scope, holding, Decimal.new(1))

      assert CapitalIncomes.list_incomes(scope) == []
    end
  end

  describe "simulate_sale/5" do
    alias Finance.DepotsFixtures
    alias Finance.Trades

    setup %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      holding =
        DepotsFixtures.holding_fixture(depot, %{
          isin: "DE0007164600",
          quantity: "10",
          current_price: "150",
          purchase_price: "80"
        })

      %{depot: depot, holding: holding}
    end

    defp buy(depot) do
      # An hour ago, so the lot already exists and the sale stays in this
      # year; a fixed time on 1 January lies in the future that morning.
      bought_at = DateTime.utc_now() |> DateTime.add(-1, :hour) |> DateTime.truncate(:second)

      {:ok, 1} =
        Trades.upsert_trades(depot, [
          %{
            isin: "DE0007164600",
            name: "SAP SE",
            asset_class: "share",
            side: "buy",
            quantity: "10",
            price: "100",
            currency: "EUR",
            fees: "0",
            fx_rate_eur: "1",
            source: "comdirect",
            external_id: "b",
            executed_at: bought_at
          }
        ])
    end

    test "uses the FIFO lots and stays inside the allowance", %{
      scope: scope,
      depot: depot,
      holding: holding
    } do
      buy(depot)

      assert {:ok, sim} = Tax.simulate_sale(scope, holding, Decimal.new(4))

      assert Decimal.equal?(sim.sale.gain_eur, "200")
      assert sim.sale.status == :exact
      assert Decimal.equal?(sim.extra_tax, "0")
    end

    test "a price override above the allowance costs tax", %{
      scope: scope,
      depot: depot,
      holding: holding
    } do
      buy(depot)

      # Gain 10 × (500 − 100) = 4,000; taxable 3,000 → 750 + 41.25 Soli.
      assert {:ok, sim} = Tax.simulate_sale(scope, holding, Decimal.new(10), Decimal.new(500))
      assert Decimal.equal?(sim.extra_tax, "791.25")
      assert Decimal.equal?(sim.tax_before, "0")
    end

    test "without trades the position is an estimated opening lot", %{
      scope: scope,
      holding: holding
    } do
      assert {:ok, sim} = Tax.simulate_sale(scope, holding, Decimal.new(4))

      assert [%{trade: :opening}] = sim.sale.lots
      # 4 × (150 − 80)
      assert Decimal.equal?(sim.sale.gain_eur, "280")
      assert sim.sale.status == :estimated
    end

    test "entered fees reduce the proceeds and the gain", %{
      scope: scope,
      depot: depot,
      holding: holding
    } do
      buy(depot)

      assert {:ok, sim} =
               Tax.simulate_sale(scope, holding, Decimal.new(4), nil, Decimal.new("9.90"))

      # 4 × 150 − 9.90 proceeds, 4 × 100 cost.
      assert Decimal.equal?(sim.sale.proceeds_eur, "590.10")
      assert Decimal.equal?(sim.sale.gain_eur, "190.10")
      assert Decimal.equal?(sim.fees, "9.90")
      assert sim.fees_source == :entered
    end

    test "without fees it takes those of the depot's latest sale", %{
      scope: scope,
      depot: depot,
      holding: holding
    } do
      assert {:ok, %{fees_source: :none} = sim} =
               Tax.simulate_sale(scope, holding, Decimal.new(1))

      assert Decimal.equal?(sim.fees, "0")

      sold_at = DateTime.utc_now() |> DateTime.add(-2, :hour) |> DateTime.truncate(:second)

      {:ok, 2} =
        Trades.upsert_trades(depot, [
          %{
            isin: "DE0007164600",
            name: "SAP SE",
            asset_class: "share",
            side: "sell",
            quantity: "1",
            price: "120",
            currency: "EUR",
            fees: "4.90",
            fx_rate_eur: "1",
            source: "comdirect",
            external_id: "s-old",
            executed_at: DateTime.add(sold_at, -30, :day)
          },
          %{
            isin: "DE0007164600",
            name: "SAP SE",
            asset_class: "share",
            side: "sell",
            quantity: "1",
            price: "120",
            currency: "EUR",
            fees: "7.50",
            fx_rate_eur: "1",
            source: "comdirect",
            external_id: "s-new",
            executed_at: sold_at
          }
        ])

      assert {:ok, sim} = Tax.simulate_sale(scope, holding, Decimal.new(1))
      assert Decimal.equal?(sim.fees, "7.50")
      assert sim.fees_source == :last_sale
    end

    test "rejects negative fees", %{scope: scope, holding: holding} do
      assert {:error, :invalid_fees} =
               Tax.simulate_sale(scope, holding, Decimal.new(1), nil, Decimal.new("-1"))
    end

    test "rejects invalid quantities", %{scope: scope, holding: holding} do
      assert {:error, :quantity_exceeds_position} =
               Tax.simulate_sale(scope, holding, Decimal.new(11))

      assert {:error, :invalid_quantity} = Tax.simulate_sale(scope, holding, Decimal.new(0))
      assert {:error, :invalid_quantity} = Tax.simulate_sale(scope, holding, nil)
    end
  end

  describe "Vorabpauschale" do
    alias Finance.DepotsFixtures
    alias Finance.Holding
    alias Finance.Repo
    alias Finance.Tax.YearEndPrice
    alias Finance.Trades

    @isin "IE00B4L5Y983"

    setup %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "Broker"})

      # Bought before the broker history; the purchase date is known.
      holding =
        DepotsFixtures.holding_fixture(depot, %{
          name: "World ETF",
          type: "ETF",
          isin: @isin,
          symbol: nil,
          quantity: "10",
          purchase_date: ~D[2025-01-15],
          current_price: "120"
        })

      %{depot: depot, holding: holding}
    end

    test "lists the year-end prices it needs and stores and deletes them", %{scope: scope} do
      assert Enum.map(Tax.list_fund_prices(scope), &{&1.year, &1.price_eur}) == [
               {2024, nil},
               {2025, nil},
               {2026, nil}
             ]

      assert {:ok, _} = Tax.put_fund_price(scope, @isin, 2025, "100")
      assert {:ok, _} = Tax.put_fund_price(scope, @isin, 2025, "101.5")
      assert Decimal.equal?(Tax.fund_prices(scope)[{@isin, 2025}], "101.5")
      assert Enum.find(Tax.list_fund_prices(scope), &(&1.year == 2025)).source == "manual"

      assert :ok = Tax.delete_fund_price(scope, @isin, 2025)
      assert Tax.fund_prices(scope) == %{}
    end

    test "rejects a price that is not positive", %{scope: scope} do
      assert {:error, changeset} = Tax.put_fund_price(scope, @isin, 2025, "0")
      assert "must be greater than 0" in errors_on(changeset).price_eur
    end

    test "counts in the year it is received and reduces a later sale", %{
      scope: scope,
      depot: depot
    } do
      for {year, price} <- [{2024, "90"}, {2025, "100"}, {2026, "110"}],
          do: {:ok, _} = Tax.put_fund_price(scope, @isin, year, price)

      report = Tax.year_report(scope, 2027)

      # 2026: 10 × 100 × 0.7 × 0.032 = 22.40, received on 4 January 2027.
      assert [income] = report.incomes
      assert income.kind == "vorabpauschale"
      assert income.received_on == ~D[2027-01-04]
      assert income.depot.name == "Broker"
      assert Decimal.equal?(income.gross_eur, "22.40")
      # Teilfreistellung of an equity fund: 30 % of 22.40.
      assert Decimal.equal?(report.estimate.income, "15.68")
      assert report.missing_fund_prices == []

      # 2025: bought in January, no full month before it: 10 × 90 × 0.7 × 0.0253.
      assert [income_2025] = Tax.year_report(scope, 2026).incomes
      assert Decimal.equal?(income_2025.gross_eur, "15.94")

      {:ok, 1} =
        Trades.upsert_trades(depot, [
          %{
            isin: @isin,
            name: "World ETF",
            asset_class: "fund",
            side: "sell",
            quantity: "10",
            price: "120",
            currency: "EUR",
            fees: "0",
            fx_rate_eur: "1",
            source: "comdirect",
            external_id: "s1",
            executed_at: ~U[2027-02-01 10:00:00Z]
          }
        ])

      Repo.update_all(Holding, set: [quantity: Decimal.new(0)])

      assert [sale] = Tax.year_report(scope, 2027).sales
      assert Decimal.equal?(sale.vorabpauschale_eur, Decimal.add("15.94", "22.40"))
    end

    test "names the funds whose prices are missing", %{scope: scope} do
      {:ok, _} = Tax.put_fund_price(scope, @isin, 2026, "110")

      assert Tax.year_report(scope, 2027).missing_fund_prices == [@isin]
      assert Tax.year_report(scope, 2027).incomes == []
    end

    test "fetches missing prices from the price source", %{scope: scope} do
      Application.put_env(:finance, :price_stub_search, %{@isin => ["IWDA.AS", "EUNL.DE"]})

      Application.put_env(:finance, :price_stub_history, %{
        "IWDA.AS" => %{currency: "USD", closes: [{~D[2026-12-30], Decimal.new("120")}]},
        "EUNL.DE" => %{
          currency: "EUR",
          closes: [
            {~D[2024-12-30], Decimal.new("90")},
            {~D[2025-12-30], Decimal.new("100")},
            {~D[2026-12-29], Decimal.new("109")},
            {~D[2026-12-30], Decimal.new("110")}
          ]
        }
      })

      on_exit(fn ->
        Application.delete_env(:finance, :price_stub_search)
        Application.delete_env(:finance, :price_stub_history)
      end)

      assert Tax.fetch_fund_prices(scope) == %{fetched: 3, missing: 0}

      prices = Tax.fund_prices(scope)
      # The EUR listing wins over the first (USD) one.
      assert Decimal.equal?(prices[{@isin, 2026}], "110")
      assert Decimal.equal?(prices[{@isin, 2024}], "90")
      assert Enum.all?(Tax.list_fund_prices(scope), &(&1.source == "yahoo"))
      assert Tax.fetch_fund_prices(scope) == %{fetched: 0, missing: 0}
    end

    test "converts a listing in another currency with the rate of the day" do
      Application.put_env(:finance, :price_stub_search, %{@isin => ["IWDA.L"]})

      Application.put_env(:finance, :price_stub_history, %{
        "IWDA.L" => %{currency: "USD", closes: [{~D[2026-12-30], Decimal.new("100")}]},
        "USDEUR=X" => %{currency: "EUR", closes: [{~D[2026-12-30], Decimal.new("0.9")}]}
      })

      on_exit(fn ->
        Application.delete_env(:finance, :price_stub_search)
        Application.delete_env(:finance, :price_stub_history)
      end)

      assert {:ok, price} = YearEndPrice.fetch(@isin, 2026)
      assert Decimal.equal?(price, "90.0")
      assert {:error, :not_found} = YearEndPrice.fetch(@isin, 2025)
    end
  end

  describe "Vorabpauschale of positions without purchase date" do
    alias Finance.Depot
    alias Finance.DepotsFixtures
    alias Finance.FirstSeenPosition
    alias Finance.Repo

    @isin "IE00B4L5Y983"

    setup %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "World ETF",
        type: "ETF",
        isin: @isin,
        symbol: nil,
        quantity: "10"
      })

      Repo.update_all(Depot, set: [inserted_at: ~N[2026-03-10 08:00:00]])

      for {year, price} <- [{2025, "100"}, {2026, "110"}],
          do: {:ok, _} = Tax.put_fund_price(scope, @isin, year, price)

      :ok
    end

    test "held since the depot's first sync: the whole year, estimated", %{scope: scope} do
      Repo.update_all(FirstSeenPosition, set: [first_seen_on: ~D[2026-03-10]])

      assert [income] = Tax.year_report(scope, 2027).incomes
      assert Decimal.equal?(income.gross_eur, "22.40")
      assert income.estimated?
    end

    test "shows up later: counts from the month it was first seen", %{scope: scope} do
      Repo.update_all(FirstSeenPosition, set: [first_seen_on: ~D[2026-07-20]])

      # Six full months before July: 22.40 × 6/12.
      assert [income] = Tax.year_report(scope, 2027).incomes
      assert Decimal.equal?(income.gross_eur, "11.20")
    end
  end
end
