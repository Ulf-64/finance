defmodule Finance.Exports.StatementTest do
  use Finance.DataCase, async: true

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Exports.Statement
  alias Finance.Transactions

  setup do
    %{scope: user_scope_fixture()}
  end

  test "groups per account and derives balances from the balance anchor", %{scope: scope} do
    {:ok, account} =
      Accounts.create_account(scope, %{
        name: "Giro",
        iban: "DE12500105170648489890",
        balance: "1000.00",
        balance_date: ~D[2026-01-31]
      })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-10],
      amount: "-100.00"
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-20],
      amount: "50.00"
    })

    # After the period: between period end and anchor, must be subtracted
    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-25],
      amount: "-30.00"
    })

    transaction_fixture(scope, %{booking_date: ~D[2026-01-12], amount: "-5.00"})

    opts = [from_date: ~D[2026-01-01], to_date: ~D[2026-01-20]]
    transactions = Transactions.list_transactions(scope, opts)

    [unassigned, giro] = Statement.build(scope, transactions, opts)

    assert giro.iban == "DE12500105170648489890"
    assert giro.from == ~D[2026-01-01]
    assert giro.to == ~D[2026-01-20]
    assert Decimal.equal?(giro.closing, "1030.00")
    assert Decimal.equal?(giro.opening, "1080.00")
    assert Enum.map(giro.transactions, & &1.booking_date) == [~D[2026-01-10], ~D[2026-01-20]]

    assert unassigned.account == nil
    assert Decimal.equal?(unassigned.opening, 0)
    assert Decimal.equal?(unassigned.closing, "-5.00")
  end
end
