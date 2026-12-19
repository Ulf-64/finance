defmodule Finance.ReportsTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Reports

  defp account(scope, attrs) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{
          "name" => "Giro",
          "iban" => "DE89370400440532013000"
        })
      )

    account
  end

  test "computes opening/closing, income/expenses and a daily curve around a balance anchor",
       %{scope: scope} do
    account =
      account(scope, %{
        "name" => "DKB Giro",
        "iban" => "DE54500105173424724776",
        "balance" => "1000",
        "balance_date" => "2026-01-15"
      })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-10],
      amount: "100.00",
      payee: "Arbeitgeber",
      purpose: "Bonus"
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-20],
      amount: "-50.00",
      payee: "REWE",
      purpose: "Einkauf"
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-02-01],
      amount: "200.00",
      payee: "Arbeitgeber",
      purpose: "Februar"
    })

    report = Reports.account_balances(scope, ~D[2026-01-01], ~D[2026-01-31])

    assert [row] = report.rows
    assert Decimal.equal?(row.opening, Decimal.new("900.00"))
    assert Decimal.equal?(row.closing, Decimal.new("950.00"))
    assert Decimal.equal?(row.change, Decimal.new("50.00"))
    assert Decimal.equal?(row.change_pct, Decimal.new("5.6"))
    assert Decimal.equal?(row.income, Decimal.new("100.00"))
    assert Decimal.equal?(row.expenses, Decimal.new("50.00"))

    assert Decimal.equal?(report.total_opening, Decimal.new("900.00"))
    assert Decimal.equal?(report.total_closing, Decimal.new("950.00"))
    assert Decimal.equal?(report.total_change, Decimal.new("50.00"))
    assert Decimal.equal?(report.total_income, Decimal.new("100.00"))
    assert Decimal.equal?(report.total_expenses, Decimal.new("50.00"))

    assert {~D[2026-01-10], jan10} =
             Enum.find(row.points, fn {date, _} -> date == ~D[2026-01-10] end)

    assert Decimal.equal?(jan10, Decimal.new("1000.00"))

    assert {~D[2026-01-20], jan20} =
             Enum.find(row.points, fn {date, _} -> date == ~D[2026-01-20] end)

    assert Decimal.equal?(jan20, Decimal.new("950.00"))

    assert length(row.points) == 31
  end

  test "treats a missing balance date as an opening balance", %{scope: scope} do
    account =
      account(scope, %{
        "name" => "Tagesgeld",
        "iban" => "DE54500105173424724777",
        "balance" => "0"
      })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2025-12-20],
      amount: "50.00",
      payee: "Bank",
      purpose: "Zinsen"
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-05],
      amount: "500.00",
      payee: "Arbeitgeber",
      purpose: "Einzahlung"
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-20],
      amount: "-100.00",
      payee: "REWE",
      purpose: "Einkauf"
    })

    report = Reports.account_balances(scope, ~D[2026-01-01], ~D[2026-01-31])
    [row] = report.rows

    assert Decimal.equal?(row.opening, Decimal.new("50.00"))
    assert Decimal.equal?(row.closing, Decimal.new("450.00"))
    assert Decimal.equal?(row.change, Decimal.new("400.00"))
    assert Decimal.equal?(row.income, Decimal.new("500.00"))
    assert Decimal.equal?(row.expenses, Decimal.new("100.00"))
  end

  test "totals multiple accounts and swaps inverted dates", %{scope: scope} do
    first =
      account(scope, %{
        "name" => "Giro",
        "iban" => "DE54500105173424724776",
        "balance" => "1000",
        "balance_date" => "2026-01-15"
      })

    second =
      account(scope, %{
        "name" => "Tagesgeld",
        "iban" => "DE54500105173424724777",
        "balance" => "0"
      })

    transaction_fixture(scope, %{
      account_id: first.id,
      booking_date: ~D[2026-01-20],
      amount: "-50.00",
      purpose: "Einkauf"
    })

    transaction_fixture(scope, %{
      account_id: second.id,
      booking_date: ~D[2026-01-05],
      amount: "500.00",
      purpose: "Einzahlung"
    })

    report = Reports.account_balances(scope, ~D[2026-01-31], ~D[2026-01-01])

    assert report.from == ~D[2026-01-01]
    assert report.to == ~D[2026-01-31]
    assert length(report.rows) == 2
    assert Decimal.equal?(report.total_opening, Decimal.new("1000.00"))
    assert Decimal.equal?(report.total_closing, Decimal.new("1450.00"))
    assert Decimal.equal?(report.total_income, Decimal.new("500.00"))
    assert Decimal.equal?(report.total_expenses, Decimal.new("50.00"))
  end

  test "split parents are excluded from account balances and income/expenses", %{scope: scope} do
    alias Finance.Transactions

    account = account(scope, %{"balance" => "1000", "balance_date" => "2026-01-01"})

    parent =
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-01-10],
        amount: "-100.00",
        payee: "Supermarkt",
        purpose: "Einkauf"
      })

    {:ok, _} = Transactions.split_transaction(parent, %{"amount" => "30.00"})

    report = Reports.account_balances(scope, ~D[2026-01-01], ~D[2026-01-31])

    assert [row] = report.rows
    assert Decimal.equal?(row.closing, Decimal.new("900.00"))
    assert Decimal.equal?(report.total_expenses, Decimal.new("100.00"))
  end

  describe "currency separation" do
    test "account_balances can be restricted to one currency", %{scope: scope} do
      account = account(scope, %{"name" => "Euro", "balance" => "100"})

      {:ok, usd} =
        Finance.Accounts.create_account(scope, %{
          "name" => "Dollar",
          "balance" => "50",
          "currency" => "USD"
        })

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-01-10],
        amount: "-10.00",
        currency: "EUR",
        purpose: "euro"
      })

      transaction_fixture(scope, %{
        account_id: usd.id,
        booking_date: ~D[2026-01-10],
        amount: "-5.00",
        currency: "USD",
        purpose: "dollar"
      })

      report =
        Reports.account_balances(scope, ~D[2026-01-01], ~D[2026-01-31], currency: "USD")

      assert [row] = report.rows
      assert row.account.id == usd.id
      assert Decimal.equal?(row.closing, Decimal.new("45.00"))
      assert Decimal.equal?(report.total_expenses, Decimal.new("5.00"))
    end

    test "category reports only count the category's currency", %{scope: scope} do
      group = group_fixture(scope, "Reisen")
      {:ok, group} = Finance.Transactions.update_group(group, %{currency: "USD"})

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-10],
        amount: "-30.00",
        currency: "EUR",
        purpose: "euro"
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-11],
        amount: "-40.00",
        currency: "USD",
        purpose: "dollar"
      })

      report = Reports.category_report(scope, group.id, ~D[2026-01-01], ~D[2026-01-31])

      assert report.currency == "USD"
      assert Decimal.equal?(report.expenses, Decimal.new("40.00"))
      assert [%{amount: amount}] = report.rows
      assert Decimal.equal?(amount, Decimal.new("-40.00"))
    end
  end

  describe "category_report/4" do
    alias Finance.Transactions

    test "sums expenses and income per month and attributes splits", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")
      other = group_fixture(scope, "Freizeit")

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-10],
        amount: "-30.00"
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-20],
        amount: "-20.00"
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-02-05],
        amount: "10.00"
      })

      split =
        transaction_fixture(scope, %{
          group_id: other.id,
          booking_date: ~D[2026-02-10],
          amount: "-100.00"
        })

      {:ok, _} =
        Transactions.split_transaction(split, %{"amount" => "60.00", "group_id" => group.id})

      report = Reports.category_report(scope, group.id, ~D[2026-01-01], ~D[2026-02-28])

      assert report.category.id == group.id
      assert report.count == 4
      assert Decimal.equal?(report.expenses, Decimal.new("110.00"))
      assert Decimal.equal?(report.income, Decimal.new("10.00"))
      assert Decimal.equal?(report.net, Decimal.new("-100.00"))

      assert [jan, feb] = report.series
      assert jan.month == ~D[2026-01-01]
      assert Decimal.equal?(jan.expenses, Decimal.new("50.00"))
      assert Decimal.equal?(feb.expenses, Decimal.new("60.00"))
      assert Decimal.equal?(feb.income, Decimal.new("10.00"))
    end

    test "zero-fills months without bookings", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-15],
        amount: "-10.00"
      })

      report = Reports.category_report(scope, group.id, ~D[2026-01-01], ~D[2026-03-31])

      assert Enum.map(report.series, & &1.month) == [
               ~D[2026-01-01],
               ~D[2026-02-01],
               ~D[2026-03-01]
             ]

      assert Decimal.equal?(Enum.at(report.series, 1).expenses, Decimal.new(0))
    end

    test "compares against the previous period of equal length", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-15],
        amount: "-40.00"
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-02-15],
        amount: "-60.00"
      })

      report = Reports.category_report(scope, group.id, ~D[2026-02-01], ~D[2026-02-28])

      assert report.prev_from == ~D[2026-01-04]
      assert report.prev_to == ~D[2026-01-31]
      assert Decimal.equal?(report.prev_expenses, Decimal.new("40.00"))
      assert Decimal.equal?(report.expenses, Decimal.new("60.00"))
    end

    test "swaps inverted dates and ignores other categories", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")
      other = group_fixture(scope, "Freizeit")

      transaction_fixture(scope, %{
        group_id: group.id,
        booking_date: ~D[2026-01-15],
        amount: "-10.00"
      })

      transaction_fixture(scope, %{
        group_id: other.id,
        booking_date: ~D[2026-01-15],
        amount: "-99.00"
      })

      report = Reports.category_report(scope, group.id, ~D[2026-01-31], ~D[2026-01-01])

      assert report.from == ~D[2026-01-01]
      assert report.to == ~D[2026-01-31]
      assert report.count == 1
      assert Decimal.equal?(report.expenses, Decimal.new("10.00"))
    end
  end

  describe "balance calibration" do
    setup %{scope: scope} do
      account =
        account(scope, %{"name" => "Giro", "balance" => "1000", "balance_date" => "2026-01-01"})

      for {date, amount, purpose} <- [
            {~D[2026-01-05], "-100.00", "a"},
            {~D[2026-01-15], "-50.00", "b"},
            {~D[2026-01-25], "200.00", "c"}
          ] do
        transaction_fixture(scope, %{
          account_id: account.id,
          booking_date: date,
          amount: amount,
          purpose: purpose
        })
      end

      %{account: account}
    end

    test "a support point resets the curve on its day and later days continue from it",
         %{scope: scope, account: account} do
      # Computed balance on 2026-01-10 would be 900; the user corrects it to 950.
      {:ok, _} =
        Reports.create_calibration(scope, %{
          account_id: account.id,
          date: ~D[2026-01-10],
          balance: "950"
        })

      report = Reports.account_balances(scope, ~D[2026-01-01], ~D[2026-01-31])
      [row] = report.rows
      points = Map.new(row.points)

      assert Decimal.equal?(points[~D[2026-01-09]], "900")
      assert Decimal.equal?(points[~D[2026-01-10]], "950")
      assert Decimal.equal?(points[~D[2026-01-15]], "900")
      assert Decimal.equal?(row.closing, "1100")
      assert Decimal.equal?(row.opening, "1000")
    end

    test "before any anchor the balance is computed back from the earliest support point",
         %{scope: scope} do
      account = account(scope, %{"name" => "Ohne Saldo", "iban" => "DE02120300000000202051"})

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-02-10],
        amount: "-30.00",
        purpose: "d"
      })

      {:ok, calibration} =
        Reports.create_calibration(scope, %{
          account_id: account.id,
          date: ~D[2026-02-20],
          balance: "70"
        })

      # Without a balance_date the stored balance (nil) is no opening balance.
      account = %{account | balance: nil}

      assert Decimal.equal?(Reports.balance_at(account, [], ~D[2026-02-01], [calibration]), "70")

      transactions = Finance.Transactions.list_transactions(scope, account_id: account.id)

      assert Decimal.equal?(
               Reports.balance_at(account, transactions, ~D[2026-02-01], [calibration]),
               "100"
             )
    end

    test "support points are scoped to the user's own accounts", %{account: account} do
      other_scope = Finance.AccountsFixtures.user_scope_fixture()

      assert {:error, changeset} =
               Reports.create_calibration(other_scope, %{
                 account_id: account.id,
                 date: ~D[2026-01-10],
                 balance: "1"
               })

      assert %{account_id: [_]} = errors_on(changeset)
    end

    test "one support point per account and day", %{scope: scope, account: account} do
      attrs = %{account_id: account.id, date: ~D[2026-01-10], balance: "1"}
      assert {:ok, calibration} = Reports.create_calibration(scope, attrs)
      assert {:error, changeset} = Reports.create_calibration(scope, attrs)
      assert %{date: [_]} = errors_on(changeset)

      assert :ok = Reports.delete_calibration(scope, calibration.id)
      assert Reports.list_calibrations(scope) == []
    end
  end
end
