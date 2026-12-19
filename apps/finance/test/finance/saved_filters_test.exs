defmodule Finance.SavedFiltersTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.SavedFilters

  test "creates, lists and deletes a filter", %{scope: scope} do
    assert {:ok, filter} = SavedFilters.create(scope, "Alle Zeiträume", %{"all" => "1"})
    assert [listed] = SavedFilters.list(scope)
    assert listed.id == filter.id
    assert listed.name == "Alle Zeiträume"
    assert listed.params == %{"all" => "1"}

    assert {:ok, _} = SavedFilters.delete(scope, filter.id)
    assert SavedFilters.list(scope) == []
  end

  test "rejects a duplicate name", %{scope: scope} do
    assert {:ok, _} = SavedFilters.create(scope, "Januar", %{"from" => "2026-01-01"})
    assert {:error, changeset} = SavedFilters.create(scope, "Januar", %{"all" => "1"})
    assert changeset.errors[:name]
  end

  test "is scoped to its owner", %{scope: scope} do
    assert {:ok, filter} = SavedFilters.create(scope, "Alle", %{"all" => "1"})
    other_scope = user_scope_fixture()

    assert SavedFilters.list(other_scope) == []
    assert {:error, :not_found} = SavedFilters.delete(other_scope, filter.id)
  end
end
