defmodule Finance.Merchants.AssignmentsTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts.Scope
  alias Finance.Merchants.Assignments
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions.ImportWriter
  alias Finance.Transactions.SubscriptionDetector

  setup do
    scope = Scope.for_user(user_fixture())
    %{scope: scope}
  end

  # A girocard payment the bank collects in its own name: the merchant is
  # only in the purpose text.
  defp girocard!(scope, purpose, attrs \\ %{}) do
    transaction_fixture(
      scope,
      Map.merge(%{payee: "Musterbank AG", purpose: purpose, amount: "-12.80"}, attrs)
    )
  end

  defp merchant(transaction), do: Repo.get!(Transaction, transaction.id).merchant

  test "a purpose-pattern assignment overrides the counterparty", %{scope: scope} do
    bakery = girocard!(scope, "GIROCARD TERMINAL 66123456 BAECKEREI KORN 2026-01-15T08:12")
    other = girocard!(scope, "GIROCARD TERMINAL 66999999 2026-01-15T10:00")
    untouched = transaction_fixture(scope, %{payee: "Stadtwerke"})

    assert {:ok, assignment, 1} =
             Assignments.create(scope, %{
               "expression" => "purpose:66123456",
               "name" => "Bäckerei Korn"
             })

    assert assignment.name == "Bäckerei Korn"
    assert merchant(bakery) == "Bäckerei Korn"
    assert merchant(other) == nil
    assert merchant(untouched) == nil

    assert SubscriptionDetector.counterparty(Repo.get!(Transaction, bakery.id)) == "Bäckerei Korn"
    assert SubscriptionDetector.counterparty(Repo.get!(Transaction, other.id)) == "Musterbank AG"
  end

  test "the oldest matching assignment wins", %{scope: scope} do
    booking = girocard!(scope, "TERMINAL 66123456 KORN")

    {:ok, _first, 1} =
      Assignments.create(scope, %{"expression" => "purpose:KORN", "name" => "Korn"})

    {:ok, _second, 0} =
      Assignments.create(scope, %{"expression" => "purpose:66123456", "name" => "Andere"})

    assert merchant(booking) == "Korn"
  end

  test "deleting an assignment restores the counterparty", %{scope: scope} do
    booking = girocard!(scope, "TERMINAL 66123456")

    {:ok, assignment, 1} =
      Assignments.create(scope, %{"expression" => "purpose:66123456", "name" => "Korn"})

    assert {:ok, 1} = Assignments.delete(scope, assignment.id)
    assert merchant(booking) == nil
    assert Assignments.list(scope) == []
  end

  test "rejects invalid expressions and blank names", %{scope: scope} do
    assert {:error, changeset} =
             Assignments.create(scope, %{"expression" => "purpose:", "name" => " "})

    assert %{expression: [_], name: [_]} = errors_on(changeset)
  end

  test "new bookings from an import get the merchant", %{scope: scope} do
    {:ok, _assignment, 0} =
      Assignments.create(scope, %{"expression" => "purpose:66123456", "name" => "Korn"})

    booking = girocard!(scope, "TERMINAL 66123456 neu")
    assert merchant(booking) == nil

    ImportWriter.announce_import(scope.user.id, 1)
    assert merchant(booking) == "Korn"
  end

  test "assignments of other users are not applied", %{scope: scope} do
    other_scope = Scope.for_user(user_fixture())
    booking = girocard!(other_scope, "TERMINAL 66123456")

    {:ok, _assignment, 0} =
      Assignments.create(scope, %{"expression" => "purpose:66123456", "name" => "Korn"})

    assert merchant(booking) == nil
    assert {:error, :not_found} = Assignments.delete(other_scope, hd(Assignments.list(scope)).id)
  end
end
