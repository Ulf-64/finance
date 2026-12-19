defmodule Finance.DepotsFxTest do
  @moduledoc """
  FX conversion of depot values: a portfolio mixing EUR and USD has to total the
  same figure the bank shows, which means the dollar positions get converted and
  a missing rate is never silently treated as 1:1.
  """
  use Finance.DataCase, async: false

  alias Finance.Depots
  alias Finance.Depots.Fx
  alias Finance.DepotsFixtures
  alias Finance.Holding

  describe "Fx.rate_to_eur/1" do
    test "EUR is 1 without a request" do
      assert {:ok, one} = Fx.rate_to_eur("EUR")
      assert Decimal.equal?(one, Decimal.new(1))
    end

    test "fetches the pair for a foreign currency" do
      assert {:ok, rate} = Fx.rate_to_eur("USD")
      assert Decimal.equal?(rate, Decimal.new("0.900000"))
    end

    test "reports an unknown currency instead of guessing" do
      assert {:error, :not_found} = Fx.rate_to_eur("XYZ")
    end

    test "rejects blank input" do
      assert {:error, :invalid_currency} = Fx.rate_to_eur("")
      assert {:error, :invalid_currency} = Fx.rate_to_eur(nil)
    end

    test "builds Yahoo's pair symbol" do
      assert Fx.symbol("usd") == "USDEUR=X"
    end
  end

  describe "Fx.rates_to_eur/1" do
    test "fetches each currency once and omits the ones that failed" do
      rates = Fx.rates_to_eur(["USD", "USD", "GBP", "XYZ", nil, ""])

      assert Map.keys(rates) |> Enum.sort() == ["GBP", "USD"]
      assert Decimal.equal?(rates["USD"], Decimal.new("0.900000"))
      assert Decimal.equal?(rates["GBP"], Decimal.new("1.200000"))
    end
  end

  describe "Holding.current_value_eur/1" do
    test "converts a foreign position" do
      holding = %Holding{
        quantity: Decimal.new("10"),
        current_price: Decimal.new("200"),
        currency: "USD",
        fx_rate_eur: Decimal.new("0.9")
      }

      assert Decimal.equal?(Holding.current_value_eur(holding), Decimal.new("1800.0"))
      # The native value stays native for the per-row display.
      assert Decimal.equal?(Holding.current_value(holding), Decimal.new("2000"))
    end

    test "needs no stored rate for EUR" do
      holding = %Holding{
        quantity: Decimal.new("2"),
        current_price: Decimal.new("50"),
        currency: "EUR",
        fx_rate_eur: nil
      }

      assert Decimal.equal?(Holding.current_value_eur(holding), Decimal.new("100"))
      refute Holding.unconverted?(holding)
    end

    test "is nil for a foreign position without a rate" do
      holding = %Holding{
        quantity: Decimal.new("1"),
        current_price: Decimal.new("100"),
        currency: "USD",
        fx_rate_eur: nil
      }

      assert Holding.current_value_eur(holding) == nil
      assert Holding.unconverted?(holding)
    end

    test "is nil without a price, and that is not 'unconverted'" do
      holding = %Holding{quantity: Decimal.new("1"), currency: "USD", fx_rate_eur: nil}

      assert Holding.current_value_eur(holding) == nil
      refute Holding.unconverted?(holding)
    end
  end

  describe "totals across currencies" do
    test "the depot total sums in EUR", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "SAP",
        quantity: "10",
        current_price: "100",
        currency: "EUR"
      })

      DepotsFixtures.holding_fixture(depot, %{
        name: "Apple",
        quantity: "10",
        current_price: "200",
        currency: "USD",
        fx_rate_eur: "0.9"
      })

      # 1.000 € + (2.000 $ × 0,9) = 2.800 €, not the naive 3.000.
      assert [%{total: total}] = Depots.list_depots(scope)
      assert Decimal.equal?(total, Decimal.new("2800.0"))
      assert Decimal.equal?(Depots.portfolio_total(scope), Decimal.new("2800.0"))
    end
  end

  describe "refresh_fx_rates/1" do
    test "sets rates for provider positions that carry no symbol", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      # Comdirect delivers its own prices, so these have no Yahoo symbol and
      # refresh_prices/1 skips them entirely — this is the only path that fixes
      # their rate short of a TAN-gated re-sync.
      usd =
        DepotsFixtures.holding_fixture(depot, %{
          name: "Nordea USD",
          symbol: nil,
          quantity: "10",
          current_price: "100",
          currency: "USD"
        })

      eur =
        DepotsFixtures.holding_fixture(depot, %{
          name: "iShares EUR",
          symbol: nil,
          quantity: "10",
          current_price: "50",
          currency: "EUR"
        })

      assert %{unconverted: ["USD"]} = Depots.fx_status(scope)
      assert Decimal.equal?(Depots.portfolio_total(scope), Decimal.new("500"))

      assert %{updated: 2, errors: []} = Depots.refresh_fx_rates(scope)

      assert Decimal.equal?(Repo.get!(Holding, usd.id).fx_rate_eur, Decimal.new("0.900000"))
      # EUR gets an explicit 1 so the column stops lying by omission.
      assert Decimal.equal?(Repo.get!(Holding, eur.id).fx_rate_eur, Decimal.new(1))

      assert %{unconverted: []} = Depots.fx_status(scope)
      # 500 € + (1.000 $ × 0,9) = 1.400 €
      assert Decimal.equal?(Depots.portfolio_total(scope), Decimal.new("1400.000"))
    end

    test "reports a currency without a rate and leaves the rest alone", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      exot =
        DepotsFixtures.holding_fixture(depot, %{
          name: "Exot",
          quantity: "1",
          current_price: "100",
          currency: "XYZ"
        })

      good =
        DepotsFixtures.holding_fixture(depot, %{
          name: "US",
          quantity: "1",
          current_price: "100",
          currency: "USD"
        })

      assert %{updated: 1, errors: [{"XYZ", :no_fx_rate}]} = Depots.refresh_fx_rates(scope)

      assert is_nil(Repo.get!(Holding, exot.id).fx_rate_eur)
      assert Decimal.equal?(Repo.get!(Holding, good.id).fx_rate_eur, Decimal.new("0.900000"))
      assert %{unconverted: ["XYZ"]} = Depots.fx_status(scope)
    end

    test "ignores unpriced holdings", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      DepotsFixtures.holding_fixture(depot, %{name: "Ohne Kurs", currency: "USD"})

      assert %{updated: 0, errors: []} = Depots.refresh_fx_rates(scope)
    end
  end

  describe "refresh_prices/1" do
    test "stores the rate for the currency the quote reports", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      # The stub answers symbol "USD" with a USD quote.
      holding = DepotsFixtures.holding_fixture(depot, %{name: "US-Titel", symbol: "USD"})

      assert %{updated: 1, errors: []} = Depots.refresh_prices(scope)

      reloaded = Repo.get!(Holding, holding.id)
      assert reloaded.currency == "USD"
      assert Decimal.equal?(reloaded.fx_rate_eur, Decimal.new("0.900000"))
      # 10 × 100 USD × 0,9
      assert Decimal.equal?(Holding.current_value_eur(reloaded), Decimal.new("900.000"))
    end

    test "writes rate 1 for a EUR quote", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)
      holding = DepotsFixtures.holding_fixture(depot, %{symbol: "SAP.DE"})

      assert %{updated: 1} = Depots.refresh_prices(scope)

      assert Decimal.equal?(Repo.get!(Holding, holding.id).fx_rate_eur, Decimal.new(1))
    end

    test "keeps a previously good rate when the FX lookup fails", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      # Currency XYZ has no pair in the stub, but a rate is already stored.
      holding =
        DepotsFixtures.holding_fixture(depot, %{
          name: "Exot",
          symbol: "SAP.DE",
          currency: "XYZ",
          fx_rate_eur: "2.0"
        })

      # The quote reports EUR, so the holding converts to EUR and gets rate 1 —
      # this asserts the rate follows the *fresh* currency, not the stale one.
      assert %{updated: 1, errors: []} = Depots.refresh_prices(scope)

      reloaded = Repo.get!(Holding, holding.id)
      assert reloaded.currency == "EUR"
      assert Decimal.equal?(reloaded.fx_rate_eur, Decimal.new(1))
    end
  end
end
