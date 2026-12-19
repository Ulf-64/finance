defmodule Finance.DashboardTest do
  use Finance.DataCase, async: false

  import Finance.BankingFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Dashboard
  alias Finance.Depots
  alias Finance.Transactions

  defp account(scope, attrs \\ %{}) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{
          "name" => "Giro",
          "iban" => "DE89370400440532013000",
          "balance" => "0"
        })
      )

    account
  end

  test "aggregates cash, depots, recent transactions and alerts", %{scope: scope} do
    account = account(scope, %{"balance" => "500"})

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-10],
      amount: "-100.00",
      purpose: "Einkauf"
    })

    {:ok, depot} = Depots.create_depot(scope, %{"name" => "Depot", "bank" => "DKB"})

    {:ok, _holding} =
      Depots.create_holding(depot, %{
        "name" => "Muster ETF",
        "type" => "ETF",
        "quantity" => "10",
        "currency" => "EUR",
        "current_price" => "50",
        "fx_rate_eur" => "1"
      })

    {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
    {:ok, group} = Transactions.update_group(group, %{budget_amount: "100"})

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: Date.utc_today(),
      amount: "-250.00",
      group_id: group.id,
      purpose: "Budget"
    })

    bank_connection_fixture(scope, %{
      status: "active",
      consent_valid_until: DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)
    })

    transaction_fixture(scope, %{account_id: nil, purpose: "Ohne Konto"})

    summary = Dashboard.summary(scope)

    assert summary.cash_balances == [{"EUR", Decimal.new("150.0")}]
    assert Decimal.equal?(summary.depot_total, Decimal.new("500.00"))
    assert summary.wealth_balances == [{"EUR", Decimal.new("650.0")}]
    assert length(summary.accounts) == 1
    assert length(summary.depots) == 1
    assert length(summary.recent) == 3
    assert length(summary.budgets) == 1
    assert length(summary.expiring_consents) == 1
    assert summary.unassigned_count == 1
  end

  test "warns about a trough within the same horizon the push alert uses", %{scope: scope} do
    account(scope, %{"balance" => "1000"})

    # A quarterly debit due in about 45 days: beyond a 30-day view, inside
    # the 90 days the notification check looks ahead.
    last = Date.add(Date.utc_today(), -45)

    for months_back <- [6, 3, 0] do
      transaction_fixture(scope, %{
        booking_date: Date.shift(last, month: -months_back),
        payee: "Versicherung",
        amount: "-2000.00",
        purpose: "Beitrag #{months_back}"
      })
    end

    summary = Dashboard.summary(scope)

    assert summary.liquidity_days == Finance.Liquidity.default_horizon_days()
    assert summary.liquidity_tight?
  end

  test "limits recent transactions", %{scope: scope} do
    account = account(scope)

    for i <- 1..10 do
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: Date.add(~D[2026-01-01], i),
        amount: "-1.00",
        purpose: "Buchung #{i}"
      })
    end

    assert length(Dashboard.summary(scope).recent) == 8
  end

  test "works for a user without data", %{scope: scope} do
    summary = Dashboard.summary(scope)

    assert summary.accounts == []
    assert summary.depots == []
    assert summary.recent == []
    assert summary.budgets == []
    assert summary.expiring_consents == []
    assert summary.unassigned_count == 0
    assert summary.wealth_balances == [{"EUR", Decimal.new(0)}]
  end

  test "excludes closed accounts from the cash total and account list", %{scope: scope} do
    account(scope, %{"name" => "Offen", "balance" => "100"})

    account(scope, %{
      "name" => "Alt",
      "iban" => "DE02120300000000202051",
      "balance" => "50",
      "closed" => true
    })

    summary = Dashboard.summary(scope)

    assert summary.cash_balances == [{"EUR", Decimal.new("100")}]
    assert Enum.map(summary.accounts, & &1.name) == ["Offen"]
  end

  test "sums income and expenses of the current month so far", %{scope: scope} do
    today = Date.utc_today()
    last_month = today |> Date.beginning_of_month() |> Date.add(-1)

    transaction_fixture(scope, %{booking_date: today, amount: "1200.00", purpose: "Gehalt"})
    transaction_fixture(scope, %{booking_date: today, amount: "-80.50", purpose: "Einkauf"})
    # Bookings of the previous month stay out of the current month.
    transaction_fixture(scope, %{booking_date: last_month, amount: "-999.00", purpose: "Alt"})

    summary = Dashboard.summary(scope)

    assert Decimal.equal?(summary.month_income, Decimal.new("1200.00"))
    assert Decimal.equal?(summary.month_expenses, Decimal.new("80.50"))
  end

  test "reports the most recent bank fetch over all connections", %{scope: scope} do
    assert Dashboard.summary(scope).last_synced_at == nil

    older = ~U[2026-11-30 08:00:00Z]
    newer = ~U[2026-12-01 09:30:00Z]

    for synced_at <- [older, newer, nil] do
      scope
      |> bank_connection_fixture()
      |> Ecto.Changeset.change(last_synced_at: synced_at)
      |> Finance.Repo.update!()
    end

    assert Dashboard.summary(scope).last_synced_at == newer
  end
end
