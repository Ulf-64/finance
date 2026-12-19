defmodule Finance.CategoryGroupsTest do
  use Finance.DataCase, async: false

  alias Finance.CategoryGroups
  alias Finance.Repo
  alias Finance.TransactionGroup
  alias Finance.Transactions

  defp group!(scope, name, parent \\ nil) do
    {:ok, group} =
      CategoryGroups.create(scope, %{"name" => name, "parent_id" => parent && parent.id})

    group
  end

  defp category!(scope, name, group \\ nil) do
    {:ok, category} =
      Transactions.create_group(scope, %{name: name, category_group_id: group && group.id})

    category
  end

  describe "create/2 and update/2" do
    test "creates nested groups with names unique among siblings", %{scope: scope} do
      privat = group!(scope, "Privat")
      auto = group!(scope, "Auto", privat)
      assert auto.parent_id == privat.id

      assert {:error, changeset} = CategoryGroups.create(scope, %{"name" => "Privat"})
      assert %{name: [_]} = errors_on(changeset)

      # Same name on another level is fine.
      assert {:ok, _} = CategoryGroups.create(scope, %{"name" => "Auto"})
    end

    test "rejects a parent of another user", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      foreign = group!(other, "Fremd")

      assert {:error, changeset} =
               CategoryGroups.create(scope, %{"name" => "X", "parent_id" => foreign.id})

      assert %{parent_id: [_]} = errors_on(changeset)
    end

    test "rejects moving a group into itself or its descendants", %{scope: scope} do
      a = group!(scope, "A")
      b = group!(scope, "B", a)

      assert {:error, cs} = CategoryGroups.update(scope, a, %{"parent_id" => a.id})
      assert %{parent_id: [_]} = errors_on(cs)
      assert {:error, cs} = CategoryGroups.update(scope, a, %{"parent_id" => b.id})
      assert %{parent_id: [_]} = errors_on(cs)

      assert {:ok, moved} = CategoryGroups.update(scope, b, %{"parent_id" => nil})
      assert is_nil(moved.parent_id)
    end
  end

  describe "delete/2" do
    test "moves subgroups and categories one level up", %{scope: scope} do
      top = group!(scope, "Top")
      middle = group!(scope, "Middle", top)
      leaf = group!(scope, "Leaf", middle)
      cat = category!(scope, "Kat", middle)

      assert {:ok, _} = CategoryGroups.delete(scope, middle)

      assert Repo.get!(Finance.CategoryGroup, leaf.id).parent_id == top.id
      assert Repo.get!(TransactionGroup, cat.id).category_group_id == top.id
    end

    test "refuses when a subgroup would collide one level up", %{scope: scope} do
      outer = group!(scope, "Outer")
      group!(scope, "Auto", outer)
      inner = group!(scope, "Inner", outer)
      group!(scope, "Auto", inner)

      assert {:error, :name_conflict} = CategoryGroups.delete(scope, inner)
      assert Repo.get(Finance.CategoryGroup, inner.id)
    end
  end

  describe "tree/1" do
    test "nests groups and categories, sorted by name", %{scope: scope} do
      privat = group!(scope, "Privat")
      auto = group!(scope, "Auto", privat)
      category!(scope, "Versicherung", auto)
      category!(scope, "Freizeit", privat)
      category!(scope, "Sonstiges")

      %{groups: [privat_node], categories: [%{name: "Sonstiges"}]} = CategoryGroups.tree(scope)

      assert privat_node.group.name == "Privat"

      assert [%{group: %{name: "Auto"}, categories: [%{name: "Versicherung"}]}] =
               privat_node.children

      assert [%{name: "Freizeit"}] = privat_node.categories
    end

    test "only contains the user's own data", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      group!(other, "Fremd")
      assert %{groups: [], categories: []} = CategoryGroups.tree(scope)
    end
  end

  describe "category_options/1" do
    test "labels categories with their group path, sorted by path", %{scope: scope} do
      privat = group!(scope, "Privat")
      auto = group!(scope, "Auto", privat)
      versicherung = category!(scope, "Versicherung", auto)
      bargeld = category!(scope, "Bargeld")

      assert CategoryGroups.category_options(scope) == [
               {"Bargeld", bargeld.id},
               {"Privat › Auto › Versicherung", versicherung.id}
             ]
    end
  end

  describe "ensure_path/2" do
    test "finds or creates the group chain and returns the leaf group", %{scope: scope} do
      privat = group!(scope, "Privat")

      leaf = CategoryGroups.ensure_path(scope.user.id, ["Privat", "Auto"])
      assert leaf.name == "Auto"
      assert leaf.parent_id == privat.id

      assert CategoryGroups.ensure_path(scope.user.id, ["Privat", "Auto"]).id == leaf.id
      assert is_nil(CategoryGroups.ensure_path(scope.user.id, []))
    end
  end

  describe "rows_with_totals/2" do
    test "rolls amounts up into groups and drops empty branches", %{scope: scope} do
      privat = group!(scope, "Privat")
      auto = group!(scope, "Auto", privat)
      leer = group!(scope, "Leer")
      versicherung = category!(scope, "Versicherung", auto)
      tanken = category!(scope, "Tanken", auto)
      kino = category!(scope, "Kino", privat)
      category!(scope, "Ohne Umsatz", leer)

      amounts = %{
        versicherung.id => Decimal.new("100"),
        tanken.id => Decimal.new("50"),
        kino.id => Decimal.new("20"),
        nil => Decimal.new("5")
      }

      rows = CategoryGroups.rows_with_totals(CategoryGroups.tree(scope), amounts)

      assert Enum.map(rows, &{&1.kind, &1.name, &1.depth, Decimal.to_string(&1.total)}) == [
               {:group, "Privat", 0, "170"},
               {:group, "Auto", 1, "150"},
               {:category, "Versicherung", 2, "100"},
               {:category, "Tanken", 2, "50"},
               {:category, "Kino", 1, "20"},
               {:category, "Sonstiges", 0, "5"}
             ]
    end
  end

  describe "budget_rows/2" do
    defp budget(category, limit, spend, interval \\ "monthly") do
      limit = Decimal.new(limit)
      spend = Decimal.new(spend)

      %{
        group: category,
        budget_amount: limit,
        budget_interval: interval,
        current_spend: spend,
        progress_pct: spend |> Decimal.div(limit) |> Decimal.mult(100) |> Decimal.to_float()
      }
    end

    test "sums budgets per group and keeps only branches with budgets", %{scope: scope} do
      privat = group!(scope, "Privat")
      leer = group!(scope, "Leer")
      kino = category!(scope, "Kino", privat)
      essen = category!(scope, "Essen", privat)
      category!(scope, "Ohne Budget", leer)
      bargeld = category!(scope, "Bargeld")

      budgets = [budget(kino, "50", "10"), budget(essen, "100", "90"), budget(bargeld, "20", "5")]

      rows = CategoryGroups.budget_rows(CategoryGroups.tree(scope), budgets)

      assert Enum.map(rows, &{&1.kind, &1.name, &1.depth}) == [
               {:group, "Privat", 0},
               {:category, "Essen", 1},
               {:category, "Kino", 1},
               {:category, "Bargeld", 0}
             ]

      [privat_row | _] = rows
      assert Decimal.equal?(privat_row.budget_amount, Decimal.new("150"))
      assert Decimal.equal?(privat_row.current_spend, Decimal.new("100"))
      assert_in_delta privat_row.progress_pct, 66.67, 0.01
    end

    test "a group with mixed intervals has no summed total", %{scope: scope} do
      privat = group!(scope, "Privat")
      kino = category!(scope, "Kino", privat)
      essen = category!(scope, "Essen", privat)

      budgets = [budget(kino, "50", "10"), budget(essen, "1200", "100", "yearly")]

      rows = CategoryGroups.budget_rows(CategoryGroups.tree(scope), budgets)

      assert [
               %{
                 kind: :group,
                 name: "Privat",
                 budget_amount: nil,
                 budget_interval: nil,
                 current_spend: nil
               }
               | _
             ] = rows
    end
  end
end
