defmodule Finance.AccountGroupsTest do
  use Finance.DataCase, async: false

  alias Finance.Account
  alias Finance.AccountGroup
  alias Finance.AccountGroups
  alias Finance.Accounts
  alias Finance.Repo

  defp group!(scope, name, parent \\ nil) do
    {:ok, group} =
      AccountGroups.create(scope, %{"name" => name, "parent_id" => parent && parent.id})

    group
  end

  defp account!(scope, name, iban, group \\ nil) do
    {:ok, account} =
      Accounts.create_account(scope, %{
        name: name,
        iban: iban,
        account_group_id: group && group.id
      })

    account
  end

  describe "create/2 and update/2" do
    test "creates nested groups with names unique among siblings", %{scope: scope} do
      privat = group!(scope, "Privat")
      banken = group!(scope, "Banken", privat)
      assert banken.parent_id == privat.id

      assert {:error, changeset} = AccountGroups.create(scope, %{"name" => "Privat"})
      assert %{name: [_]} = errors_on(changeset)

      # Same name on another level is fine.
      assert {:ok, _} = AccountGroups.create(scope, %{"name" => "Banken"})
    end

    test "rejects a parent of another user", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      foreign = group!(other, "Fremd")

      assert {:error, changeset} =
               AccountGroups.create(scope, %{"name" => "X", "parent_id" => foreign.id})

      assert %{parent_id: [_]} = errors_on(changeset)
    end

    test "rejects moving a group into itself or its descendants", %{scope: scope} do
      a = group!(scope, "A")
      b = group!(scope, "B", a)

      assert {:error, cs} = AccountGroups.update(scope, a, %{"parent_id" => a.id})
      assert %{parent_id: [_]} = errors_on(cs)
      assert {:error, cs} = AccountGroups.update(scope, a, %{"parent_id" => b.id})
      assert %{parent_id: [_]} = errors_on(cs)
    end

    test "persists display attributes", %{scope: scope} do
      assert {:ok, group} =
               AccountGroups.create(scope, %{
                 "name" => "Banken",
                 "icon" => "hero-building-library",
                 "sort" => 2,
                 "perspective" => "Privat",
                 "expanded" => "false",
                 "sidebar" => "false"
               })

      assert group.icon == "hero-building-library"
      assert group.sort == 2
      assert group.perspective == "Privat"
      refute group.expanded
      refute group.sidebar
    end

    test "lists groups by manual sort, then name", %{scope: scope} do
      {:ok, _} = AccountGroups.create(scope, %{"name" => "A", "sort" => 2})
      {:ok, _} = AccountGroups.create(scope, %{"name" => "B", "sort" => 0})

      assert ["B", "A"] = Enum.map(AccountGroups.list(scope), & &1.name)
    end
  end

  describe "assigning accounts" do
    test "accepts own groups and rejects foreign ones", %{scope: scope} do
      privat = group!(scope, "Privat")
      account = account!(scope, "Giro", "DE89370400440532013000", privat)
      assert account.account_group_id == privat.id

      other = Finance.AccountsFixtures.user_scope_fixture()
      foreign = group!(other, "Fremd")

      assert {:error, changeset} =
               Accounts.update_account(account, %{account_group_id: foreign.id})

      assert %{account_group_id: [_]} = errors_on(changeset)
    end
  end

  describe "delete/2" do
    test "moves subgroups and accounts one level up", %{scope: scope} do
      top = group!(scope, "Top")
      middle = group!(scope, "Middle", top)
      leaf = group!(scope, "Leaf", middle)
      account = account!(scope, "Giro", "DE89370400440532013000", middle)

      assert {:ok, _} = AccountGroups.delete(scope, middle)

      assert Repo.get!(AccountGroup, leaf.id).parent_id == top.id
      assert Repo.get!(Account, account.id).account_group_id == top.id
    end

    test "refuses when a subgroup would collide one level up", %{scope: scope} do
      outer = group!(scope, "Outer")
      group!(scope, "Banken", outer)
      inner = group!(scope, "Inner", outer)
      group!(scope, "Banken", inner)

      assert {:error, :name_conflict} = AccountGroups.delete(scope, inner)
      assert Repo.get(AccountGroup, inner.id)
    end
  end

  describe "tree/2" do
    test "arranges the given accounts along the groups", %{scope: scope} do
      privat = group!(scope, "Privat")
      banken = group!(scope, "Banken", privat)
      account!(scope, "Giro", "DE89370400440532013000", banken)
      account!(scope, "Bar", "DE02120300000000202051")

      %{groups: [privat_node], accounts: [%{name: "Bar"}]} =
        AccountGroups.tree(scope, Accounts.list_accounts(scope))

      assert privat_node.group.name == "Privat"
      assert privat_node.accounts == []
      assert [%{group: %{name: "Banken"}, accounts: [%{name: "Giro"}]}] = privat_node.children
    end

    test "only contains the user's own groups", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      group!(other, "Fremd")
      assert %{groups: [], accounts: []} = AccountGroups.tree(scope, [])
    end
  end

  describe "group_options/2" do
    test "labels groups with their path and leaves out the excluded branch", %{scope: scope} do
      privat = group!(scope, "Privat")
      banken = group!(scope, "Banken", privat)
      geschaeft = group!(scope, "Geschäft")

      assert AccountGroups.group_options(scope) == [
               {"Geschäft", geschaeft.id},
               {"Privat", privat.id},
               {"Privat › Banken", banken.id}
             ]

      assert AccountGroups.group_options(scope, privat.id) == [{"Geschäft", geschaeft.id}]
    end
  end

  describe "ensure_path/2" do
    test "finds or creates the group chain and returns the leaf group", %{scope: scope} do
      privat = group!(scope, "Privat")

      leaf = AccountGroups.ensure_path(scope.user.id, ["Privat", "Banken"])
      assert leaf.name == "Banken"
      assert leaf.parent_id == privat.id

      assert AccountGroups.ensure_path(scope.user.id, ["Privat", "Banken"]).id == leaf.id
      assert is_nil(AccountGroups.ensure_path(scope.user.id, []))
    end
  end
end
