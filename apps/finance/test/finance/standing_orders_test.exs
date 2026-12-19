defmodule Finance.StandingOrdersTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Payments
  alias Finance.StandingOrders

  setup do
    scope = Scope.for_user(user_fixture())

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "1000"
      })

    %{scope: scope, account: account}
  end

  defp order_attrs(account, overrides \\ %{}) do
    Map.merge(
      %{
        "account_id" => to_string(account.id),
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850",
        "interval" => "monthly",
        "next_due_on" => "2026-01-31"
      },
      overrides
    )
  end

  test "refuses another user's account", %{account: account} do
    other = Scope.for_user(user_fixture())
    assert {:error, :account_not_found} = StandingOrders.create(other, order_attrs(account))
  end

  test "materialize_due/1 creates a draft and advances the due date", %{
    scope: scope,
    account: account
  } do
    {:ok, order} = StandingOrders.create(scope, order_attrs(account))

    assert StandingOrders.materialize_due(~D[2026-01-30]) == 0
    assert StandingOrders.materialize_due(~D[2026-01-31]) == 1

    assert [draft] = Payments.list_drafts(scope)
    assert draft.creditor_name == "Vermieter GmbH"
    assert draft.requested_execution_date == ~D[2026-01-31]

    # End-of-month dates are clamped per month and do not drift.
    assert StandingOrders.get!(scope, order.id).next_due_on == ~D[2026-02-28]
    assert StandingOrders.materialize_due(~D[2026-02-28]) == 1
    assert StandingOrders.get!(scope, order.id).next_due_on == ~D[2026-03-31]
  end

  test "materialize_due/1 skips missed periods and creates one draft", %{
    scope: scope,
    account: account
  } do
    {:ok, order} =
      StandingOrders.create(scope, order_attrs(account, %{"next_due_on" => "2026-01-15"}))

    assert StandingOrders.materialize_due(~D[2026-04-01]) == 1
    assert StandingOrders.get!(scope, order.id).next_due_on == ~D[2026-04-15]
  end

  test "materialize_due/1 deactivates an order past its end date", %{
    scope: scope,
    account: account
  } do
    {:ok, order} =
      StandingOrders.create(scope, order_attrs(account, %{"end_on" => "2026-02-15"}))

    assert StandingOrders.materialize_due(~D[2026-01-31]) == 1
    refute StandingOrders.get!(scope, order.id).active
  end

  test "occurrences/2 lists the planned dates up to the horizon and end date", %{
    scope: scope,
    account: account
  } do
    today = Date.utc_today()

    {:ok, order} =
      StandingOrders.create(
        scope,
        order_attrs(account, %{
          "interval" => "weekly",
          "next_due_on" => Date.to_iso8601(today),
          "end_on" => Date.to_iso8601(Date.shift(today, week: 2))
        })
      )

    assert StandingOrders.occurrences(order, Date.shift(today, month: 3)) == [
             today,
             Date.shift(today, week: 1),
             Date.shift(today, week: 2)
           ]

    assert length(StandingOrders.planned(scope)) == 3
  end
end
