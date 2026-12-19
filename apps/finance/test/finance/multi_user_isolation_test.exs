defmodule Finance.MultiUserIsolationTest do
  @moduledoc """
  Cross-cutting guarantees that one user never sees or reaches another user's
  data. Complements the per-context tests with an explicit A/B scenario.
  """
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures
  import Finance.DepotsFixtures

  alias Finance.{Accounts, Depots, Savings, Transactions}

  setup do
    %{a: user_scope_fixture(), b: user_scope_fixture()}
  end

  test "list_* only returns the scope's own rows", %{a: a, b: b} do
    transaction_fixture(a, %{payee: "A-Edeka", iban: nil})
    group_fixture(a, "A-Kategorie")
    depot_fixture(a, %{name: "A-Depot"})
    {:ok, _} = Accounts.create_account(a, %{name: "A-Konto", iban: "DE89370400440532013000"})
    {:ok, _} = Savings.create_goal(a, %{name: "A-Ziel", target_amount: "100"})

    assert length(Transactions.list_transactions(a)) == 1
    assert Transactions.list_transactions(b) == []

    assert Enum.any?(Transactions.list_groups(a), &(&1.name == "A-Kategorie"))
    assert Transactions.list_groups(b) == []

    assert length(Depots.list_depots(a)) == 1
    assert Depots.list_depots(b) == []

    assert length(Accounts.list_accounts(a)) == 1
    assert Accounts.list_accounts(b) == []

    assert length(Savings.list_goals(a)) == 1
    assert Savings.list_goals(b) == []
  end

  test "get_*! for another user's id raises (no IDOR)", %{a: a, b: b} do
    tx = transaction_fixture(a)
    assert_raise Ecto.NoResultsError, fn -> Transactions.get_transaction!(b, tx.id) end

    group = group_fixture(a, "A-Kategorie")
    assert_raise Ecto.NoResultsError, fn -> Transactions.get_group!(b, group.id) end

    depot = depot_fixture(a)
    assert_raise Ecto.NoResultsError, fn -> Depots.get_depot!(b, depot.id) end

    {:ok, acct} = Accounts.create_account(a, %{name: "A-Konto", iban: "DE89370400440532013000"})
    assert_raise Ecto.NoResultsError, fn -> Accounts.get_account!(b, acct.id) end

    {:ok, goal} = Savings.create_goal(a, %{name: "A-Ziel", target_amount: "100"})
    assert_raise Ecto.NoResultsError, fn -> Savings.get_goal!(b, goal.id) end
  end
end
