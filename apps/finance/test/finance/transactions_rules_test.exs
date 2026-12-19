defmodule Finance.TransactionsRulesTest do
  use Finance.DataCase, async: false

  alias Finance.Transactions
  alias Finance.TransactionsFixtures

  defp shopping(scope), do: TransactionsFixtures.group_fixture(scope, "Shopping")

  defp amazon_rule(scope, group, extra \\ %{}) do
    base = %{
      "name" => "Amazon",
      "group_id" => group.id,
      "expression" => "payee:*amazon*"
    }

    Transactions.create_rule(scope, Map.merge(base, extra))
  end

  describe "category ownership" do
    test "create_rule rejects another user's category", %{scope: scope} do
      foreign = shopping(Finance.AccountsFixtures.user_scope_fixture())

      assert {:error, changeset} = amazon_rule(scope, foreign)
      assert "ist keine eigene Kategorie" in errors_on(changeset).group_id
    end

    test "update_rule rejects another user's category", %{scope: scope} do
      foreign = shopping(Finance.AccountsFixtures.user_scope_fixture())
      {:ok, %{rule: rule}} = amazon_rule(scope, shopping(scope))

      assert {:error, changeset} = Transactions.update_rule(rule, %{"group_id" => foreign.id})
      assert "ist keine eigene Kategorie" in errors_on(changeset).group_id
    end
  end

  describe "create_rule/1 + retroactive apply" do
    test "applies only to uncategorized matching transactions", %{scope: scope} do
      group = shopping(scope)
      other = TransactionsFixtures.group_fixture(scope, "Sonstiges")

      pending =
        TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON EU", purpose: "a"})

      already =
        TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON EU", purpose: "b"})

      {:ok, _} = Transactions.set_group(scope, already, other.id)

      assert {:ok, %{applied: 1}} = amazon_rule(scope, group)

      assert Transactions.get_transaction!(scope, pending.id).group_id == group.id
      # Already-categorized transaction is left untouched.
      assert Transactions.get_transaction!(scope, already.id).group_id == other.id
    end

    test "merges tags into existing tags instead of overwriting", %{scope: scope} do
      group = shopping(scope)
      tx = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", tags: ["bestand"]})

      assert {:ok, %{applied: 1}} = amazon_rule(scope, group, %{"tags" => "online"})

      updated = Transactions.get_transaction!(scope, tx.id)
      assert Enum.sort(updated.tags) == ["bestand", "online"]
    end

    test "non-matching transactions are not touched", %{scope: scope} do
      group = shopping(scope)
      tx = TransactionsFixtures.transaction_fixture(scope, %{payee: "REWE", purpose: "c"})

      assert {:ok, %{applied: 0}} = amazon_rule(scope, group)
      assert is_nil(Transactions.get_transaction!(scope, tx.id).group_id)
    end

    test "validation error returns changeset", %{scope: scope} do
      assert {:error, changeset} =
               Transactions.create_rule(scope, %{"name" => "X", "expression" => "(rewe"})

      refute changeset.valid?
    end
  end

  describe "reclassify/1 precedence" do
    test "matching rule assigns its group to a positive amount", %{scope: scope} do
      group = TransactionsFixtures.group_fixture(scope, "Gehalt")

      {:ok, _} =
        Transactions.create_rule(scope, %{
          "name" => "Gehalt",
          "group_id" => group.id,
          "expression" => "purpose:gehalt"
        })

      tx =
        TransactionsFixtures.transaction_fixture(scope, %{
          amount: "2500.00",
          purpose: "Gehalt Mai",
          payee: "Arbeitgeber"
        })

      assert :ok = Transactions.reclassify(tx)
      assert Transactions.get_transaction!(scope, tx.id).group.name == "Gehalt"
    end

    test "matching rule beats the Sonstiges fallback", %{scope: scope} do
      group = shopping(scope)

      {:ok, _} = amazon_rule(scope, group)

      tx = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", amount: "-30.00"})

      assert :ok = Transactions.reclassify(tx)
      assert Transactions.get_transaction!(scope, tx.id).group_id == group.id
    end

    test "inactive rule is ignored by reclassify", %{scope: scope} do
      group = shopping(scope)
      {:ok, %{rule: rule}} = amazon_rule(scope, group)
      {:ok, _} = Transactions.update_rule(rule, %{"active" => "false"})

      tx = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", amount: "-30.00"})

      assert :ok = Transactions.reclassify(tx)
      # Falls through to the fallback bucket, not the rule's group.
      assert Transactions.get_transaction!(scope, tx.id).group.name == "Sonstiges"
    end
  end

  describe "apply_rules_to_pending/0" do
    test "applies all active rules to open bookings; first match wins", %{scope: scope} do
      shop = shopping(scope)
      food = TransactionsFixtures.group_fixture(scope, "Lebensmittel")

      {:ok, _} = amazon_rule(scope, shop, %{"name" => "Amazon"})

      {:ok, _} =
        Transactions.create_rule(scope, %{
          "name" => "REWE",
          "group_id" => food.id,
          "expression" => "payee:*rewe*"
        })

      a = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "a"})
      r = TransactionsFixtures.transaction_fixture(scope, %{payee: "REWE Markt", purpose: "b"})
      none = TransactionsFixtures.transaction_fixture(scope, %{payee: "Stadtwerke", purpose: "c"})

      assert Transactions.apply_rules_to_pending(scope) == 2

      assert Transactions.get_transaction!(scope, a.id).group_id == shop.id
      assert Transactions.get_transaction!(scope, r.id).group_id == food.id
      # No rule matched → stays pending.
      assert is_nil(Transactions.get_transaction!(scope, none.id).group_id)
    end

    test "leaves already-categorized bookings untouched", %{scope: scope} do
      shop = shopping(scope)
      other = TransactionsFixtures.group_fixture(scope, "Sonstiges")

      already = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "x"})
      {:ok, _} = Transactions.set_group(scope, already, other.id)

      {:ok, _} = amazon_rule(scope, shop)
      # Rule already ran on save (pending only). Re-running changes nothing more.
      assert Transactions.apply_rules_to_pending(scope) == 0
      assert Transactions.get_transaction!(scope, already.id).group_id == other.id
    end
  end

  describe "apply_rules_to_all/0" do
    test "overwrites auto and manual categories but protects splits", %{scope: scope} do
      shop = shopping(scope)
      other = TransactionsFixtures.group_fixture(scope, "Sonstiges")

      {:ok, _} = amazon_rule(scope, shop)

      # Auto-categorized (e.g. by the fallback) → should be overwritten by the rule.
      auto = TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "auto"})
      {:ok, _} = Transactions.assign_group(auto, other, "auto")

      # Manually categorized → overwritten by the rule as well.
      manual =
        TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "manual"})

      {:ok, _} = Transactions.set_group(scope, manual, other.id)

      # Split (manual multi-category allocation) → must be protected.
      split =
        TransactionsFixtures.transaction_fixture(scope, %{
          payee: "AMAZON",
          purpose: "split",
          amount: "-100.00"
        })

      {:ok, remainder} =
        Transactions.split_transaction(split, %{"amount" => "60.00", "group_id" => other.id})

      {:ok, _} =
        Transactions.split_transaction(remainder, %{"amount" => "40.00", "group_id" => shop.id})

      assert Transactions.apply_rules_to_all(scope) == 2

      assert Transactions.get_transaction!(scope, auto.id).group_id == shop.id
      assert Transactions.get_transaction!(scope, manual.id).group_id == shop.id
      assert is_nil(Transactions.get_transaction!(scope, split.id).group_id)

      parts = Transactions.list_parts(Transactions.get_transaction!(scope, split.id))
      assert Enum.sort(Enum.map(parts, & &1.group_id)) == Enum.sort([other.id, shop.id])
    end
  end

  describe "ordering and CRUD" do
    test "new rules append; move_rule swaps order", %{scope: scope} do
      g = shopping(scope)
      {:ok, %{rule: first}} = amazon_rule(scope, g, %{"name" => "First"})
      {:ok, %{rule: second}} = amazon_rule(scope, g, %{"name" => "Second"})

      assert Enum.map(Transactions.list_rules(scope), & &1.name) == ["First", "Second"]

      {:ok, _} = Transactions.move_rule(scope, second, :up)
      assert Enum.map(Transactions.list_rules(scope), & &1.name) == ["Second", "First"]

      assert {:ok, _} = Transactions.delete_rule(first)
      assert Enum.map(Transactions.list_rules(scope), & &1.name) == ["Second"]
    end
  end
end
