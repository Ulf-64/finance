defmodule Finance.DepotsComdirectTest do
  use Finance.DataCase, async: false

  import Ecto.Query

  alias Finance.Account
  alias Finance.Depots
  alias Finance.Repo
  alias Finance.Transaction

  describe "comdirect_login/2 (stubbed source)" do
    test "returns an opaque session on success" do
      assert {:ok, session} = Depots.comdirect_login("12345678", "0000")
      assert is_map(session)
    end

    test "returns an error for a failing login" do
      assert {:error, :login_failed} = Depots.comdirect_login("FAIL", "0000")
    end
  end

  describe "comdirect_sync/4 depots (stubbed source)" do
    test "stores the depot's trades once, also across re-syncs", %{scope: scope} do
      {:ok, session} = Depots.comdirect_login("12345678", "0000")
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)

      assert [depot] = Depots.list_depots(scope)
      assert [trade] = Finance.Trades.list_trades(scope)
      assert trade.depot_id == depot.id
      assert trade.external_id == "T1"
    end

    test "creates a Comdirect depot and maps the fetched positions", %{scope: scope} do
      {:ok, session} = Depots.comdirect_login("12345678", "0000")

      assert {:ok, %{depots: 1, positions: 2}} =
               Depots.comdirect_sync(scope, session, "123456", :depots)

      assert [depot] = Depots.list_depots(scope)
      assert depot.name == "Comdirect 123456789"
      assert depot.bank == "comdirect"
      assert depot.external_id == "DEPOT1"
      assert length(depot.holdings) == 2

      sap = Enum.find(depot.holdings, &(&1.name == "SAP SE"))
      assert sap.isin == "DE0007164600"
      assert sap.type == "Aktie"
      # Comdirect delivers the value directly — no Yahoo symbol needed.
      assert is_nil(sap.symbol)
      assert Decimal.equal?(sap.current_price, Decimal.new("150.0000"))
      assert Decimal.equal?(sap.quantity, Decimal.new("10"))
      # EUR position: rate 1, no lookup involved.
      assert Decimal.equal?(sap.fx_rate_eur, Decimal.new(1))
    end

    test "attaches an FX rate to foreign positions so the total matches the bank", %{
      scope: scope
    } do
      {:ok, session} = Depots.comdirect_login("12345678", "0000")
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)

      assert [depot] = Depots.list_depots(scope)
      etf = Enum.find(depot.holdings, &(&1.currency == "USD"))

      assert Decimal.equal?(etf.fx_rate_eur, Decimal.new("0.900000"))

      # 10 × 150 EUR = 1.500 €, plus 25 × 90 USD × 0,9 = 2.025 € → 3.525 €.
      # Unconverted it would have read 3.750 € and disagreed with Comdirect.
      assert Decimal.equal?(depot.total, Decimal.new("3525.000"))
      assert %{rates: %{"USD" => _}, unconverted: []} = Depots.fx_status(scope)
    end

    test "re-sync replaces holdings instead of duplicating them", %{scope: scope} do
      {:ok, session} = Depots.comdirect_login("12345678", "0000")
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)

      assert [depot] = Depots.list_depots(scope)
      assert length(depot.holdings) == 2
    end

    test "leaves accounts and bookings untouched", %{scope: scope} do
      {:ok, session} = Depots.comdirect_login("12345678", "0000")
      {:ok, _} = Depots.comdirect_sync(scope, session, "123456", :depots)

      assert Repo.all(from(a in Account, where: a.user_id == ^scope.user.id)) == []
      assert Repo.aggregate(Transaction, :count) == 0
    end
  end
end
