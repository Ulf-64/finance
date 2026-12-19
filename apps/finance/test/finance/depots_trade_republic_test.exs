defmodule Finance.DepotsTradeRepublicTest do
  use Finance.DataCase, async: false

  import Ecto.Query

  alias Finance.Account
  alias Finance.Banking.BankConnection
  alias Finance.Depots
  alias Finance.Repo
  alias Finance.Transaction

  describe "trade_republic_login/2 (stubbed source)" do
    test "returns an opaque session on success" do
      assert {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")
      assert is_map(session)
    end

    test "returns an error for a failing login" do
      assert {:error, :login_failed} = Depots.trade_republic_login("FAIL", "1234")
    end
  end

  describe "trade_republic_sync/4 depots (stubbed source)" do
    test "creates a Trade Republic depot and maps the fetched positions", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")

      assert {:ok, %{depots: 1, positions: 2}} =
               Depots.trade_republic_sync(scope, session, nil, :depots)

      assert [depot] = Depots.list_depots(scope)
      assert depot.name == "Trade Republic 1234567890"
      assert depot.bank == "Trade Republic"
      assert depot.external_id == "TR-DEPOT1"
      assert length(depot.holdings) == 2

      sap = Enum.find(depot.holdings, &(&1.name == "SAP SE"))
      assert sap.isin == "DE0007164600"
      assert sap.type == "Aktie"
      assert Decimal.equal?(sap.current_price, Decimal.new("150.0000"))
      assert Decimal.equal?(sap.quantity, Decimal.new("10"))
      assert Decimal.equal?(sap.fx_rate_eur, Decimal.new(1))
    end

    test "re-sync replaces holdings instead of duplicating them", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")
      {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :depots)
      {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :depots)

      assert [depot] = Depots.list_depots(scope)
      assert length(depot.holdings) == 2
    end

    test "leaves the cash account and bookings untouched", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")
      {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :depots)

      assert Repo.all(from(a in Account, where: a.user_id == ^scope.user.id)) == []
      assert Repo.aggregate(Transaction, :count) == 0
    end
  end

  describe "trade_republic_sync/4 accounts (stubbed source)" do
    test "imports the cash account, its balance and bookings", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")

      assert {:ok, summary} = Depots.trade_republic_sync(scope, session, nil, :accounts)
      assert summary.accounts == 1
      assert summary.inserted == 2

      assert [account] = Repo.all(from(a in Account, where: a.user_id == ^scope.user.id))
      assert account.name == "Trade Republic Verrechnungskonto 7890"
      assert account.bank == "Trade Republic"
      assert Decimal.equal?(account.balance, Decimal.new("500.00"))

      transactions = Repo.all(from(t in Transaction, where: t.account_id == ^account.id))
      assert length(transactions) == 2
      deposit = Enum.find(transactions, &(&1.amount |> Decimal.compare(Decimal.new(0)) == :gt))
      assert deposit.payer == "Einzahlung"

      connection =
        Repo.get_by!(BankConnection, user_id: scope.user.id, provider: "trade_republic")

      assert connection.status == "active"
      assert connection.aspsp_name == "Trade Republic"
      assert connection.institution_id == "10012345"
    end

    test "re-sync updates bookings instead of duplicating them", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")

      assert {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :accounts)
      assert {:ok, summary} = Depots.trade_republic_sync(scope, session, nil, :accounts)

      assert summary.inserted == 0
      assert summary.updated == 2
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "stores interest and dividend payouts on the Trade Republic depot once", %{
      scope: scope
    } do
      {:ok, session} = Depots.trade_republic_login("INTEREST", "1234")

      assert {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :accounts)
      assert {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :accounts)

      assert [dividend, interest] = Finance.CapitalIncomes.list_incomes(scope)
      assert dividend.depot.name == "Trade Republic 1234567890"
      assert dividend.kind == "dividend"
      assert dividend.received_on == ~D[2026-11-05]
      assert dividend.isin == "DE0007164600"
      assert Decimal.equal?(dividend.gross_eur, "14.68")
      assert Decimal.equal?(dividend.tax_withheld_eur, "2.34")

      assert interest.depot.name == "Trade Republic 1234567890"
      assert interest.received_on == ~D[2026-12-01]
      assert Decimal.equal?(interest.gross_eur, "1.82")

      # The depot sync later finds the same depot by its external id.
      assert {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :depots)
      assert [depot] = Depots.list_depots(scope)
      assert depot.id == interest.depot.id
    end

    test "leaves depots untouched", %{scope: scope} do
      {:ok, session} = Depots.trade_republic_login("+491701234567", "1234")
      {:ok, _} = Depots.trade_republic_sync(scope, session, nil, :accounts)

      assert Depots.list_depots(scope) == []
    end
  end
end
