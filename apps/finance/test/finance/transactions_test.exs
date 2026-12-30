defmodule Finance.TransactionsTest do
  use Finance.DataCase, async: false

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Transactions
  alias Finance.Transaction
  alias Finance.TransactionGroup

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures

  describe "list_transactions/0" do
    test "returns all transactions", %{scope: scope} do
      transaction = transaction_fixture(scope)
      assert Transactions.list_transactions(scope) == [transaction]
    end

    test "returns an empty list when no transactions exist", %{scope: scope} do
      assert Transactions.list_transactions(scope) == []
    end
  end

  describe "get_transaction!/1" do
    test "returns the transaction with the given id", %{scope: scope} do
      transaction = transaction_fixture(scope)
      assert Transactions.get_transaction!(scope, transaction.id) == transaction
    end

    test "raises Ecto.NoResultsError for unknown id", %{scope: scope} do
      assert_raise Ecto.NoResultsError, fn ->
        Transactions.get_transaction!(scope, -1)
      end
    end
  end

  describe "create_transaction/1" do
    test "with valid data creates a transaction", %{scope: scope} do
      attrs =
        valid_transaction_attributes(%{purpose: "Stromrechnung", transaction_type: "Lastschrift"})

      assert {:ok, %Transaction{} = transaction} = Transactions.create_transaction(scope, attrs)
      assert transaction.booking_date == ~D[2026-01-15]
      assert transaction.value_date == ~D[2026-01-16]
      assert transaction.status == "Gebucht"
      assert transaction.payer == "Max Mustermann"
      assert transaction.payee == "Stadtwerke"
      assert transaction.purpose == "Stromrechnung"
      assert transaction.transaction_type == "Lastschrift"
      assert transaction.iban == "DE89370400440532013000"
      assert Decimal.equal?(transaction.amount, Decimal.new("-42.50"))
      assert transaction.creditor_id == "DE98ZZZ09999999999"
      assert transaction.mandate_reference == "M-12345"
      assert transaction.customer_reference == "K-67890"
    end

    test "with missing booking_date returns error changeset", %{scope: scope} do
      attrs = valid_transaction_attributes(%{booking_date: nil})
      assert {:error, changeset} = Transactions.create_transaction(scope, attrs)
      assert %{booking_date: ["can't be blank"]} = errors_on(changeset)
    end

    test "with missing amount returns error changeset", %{scope: scope} do
      attrs = valid_transaction_attributes(%{amount: nil})
      assert {:error, changeset} = Transactions.create_transaction(scope, attrs)
      assert %{amount: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects a category owned by another user", %{scope: scope} do
      other_group = group_fixture(user_scope_fixture(), "Fremd")

      assert {:error, changeset} =
               Transactions.create_transaction(
                 scope,
                 valid_transaction_attributes(%{group_id: other_group.id})
               )

      assert %{group_id: ["ist keine eigene Kategorie"]} = errors_on(changeset)
    end
  end

  describe "update_transaction/2" do
    test "with valid data updates the transaction", %{scope: scope} do
      transaction = transaction_fixture(scope)
      attrs = %{status: "Storniert", purpose: "Korrektur"}

      assert {:ok, %Transaction{} = updated} =
               Transactions.update_transaction(transaction, attrs)

      assert updated.status == "Storniert"
      assert updated.purpose == "Korrektur"
    end

    test "marks a category chosen through the update as manual", %{scope: scope} do
      transaction = transaction_fixture(scope)
      group = group_fixture(scope, "Lebensmittel")

      assert {:ok, updated} =
               Transactions.update_transaction(transaction, %{group_id: group.id})

      assert updated.category_source == "manual"
    end

    test "clearing the category is a manual decision kept out of classification", %{
      scope: scope
    } do
      transaction = transaction_fixture(scope)
      group = group_fixture(scope, "Lebensmittel")
      {:ok, categorized} = Transactions.update_transaction(transaction, %{group_id: group.id})

      assert {:ok, cleared} =
               Transactions.update_transaction(categorized, %{group_id: nil})

      assert is_nil(cleared.group_id)
      assert cleared.category_source == "manual"
      refute Enum.any?(Transactions.list_pending(), &(&1.id == cleared.id))
      # Still counted for the "without category" banner.
      assert Transactions.count_pending(scope) == 1
    end

    test "editing other fields keeps a rule-assigned category source", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")

      transaction =
        scope
        |> transaction_fixture()
        |> Ecto.Changeset.change(group_id: group.id, category_source: "rule")
        |> Repo.update!()

      assert {:ok, updated} =
               Transactions.update_transaction(transaction, %{
                 payee: "Neuer Empfänger",
                 group_id: group.id
               })

      assert updated.category_source == "rule"
    end

    test "with invalid data returns error changeset and keeps original", %{scope: scope} do
      transaction = transaction_fixture(scope)

      assert {:error, %Ecto.Changeset{}} =
               Transactions.update_transaction(transaction, %{amount: nil})

      assert transaction == Transactions.get_transaction!(scope, transaction.id)
    end

    test "stores tags from a comma-separated string (normalized: trim, dedupe, drop empty)", %{
      scope: scope
    } do
      transaction = transaction_fixture(scope)

      assert {:ok, updated} =
               Transactions.update_transaction(transaction, %{
                 tags: " urlaub2026 ,  geschenk , urlaub2026 , "
               })

      assert updated.tags == ["urlaub2026", "geschenk"]
    end

    test "stores tags from an array directly", %{scope: scope} do
      transaction = transaction_fixture(scope)

      assert {:ok, updated} =
               Transactions.update_transaction(transaction, %{tags: ["a", "b"]})

      assert updated.tags == ["a", "b"]
    end

    test "clears tags when set to nil or empty list", %{scope: scope} do
      transaction = transaction_fixture(scope, %{tags: ["x"]})

      assert {:ok, %{tags: []}} = Transactions.update_transaction(transaction, %{tags: []})

      transaction = transaction_fixture(scope, %{tags: ["y"], purpose: "p2"})
      assert {:ok, %{tags: []}} = Transactions.update_transaction(transaction, %{tags: nil})
    end

    test "stores a free-text note and reads it back", %{scope: scope} do
      transaction = transaction_fixture(scope)

      assert {:ok, updated} =
               Transactions.update_transaction(transaction, %{notes: "Geschenk für Jonas"})

      assert updated.notes == "Geschenk für Jonas"
      assert Transactions.get_transaction!(scope, transaction.id).notes == "Geschenk für Jonas"
    end

    test "clears a previously-set note when set to empty string or nil", %{scope: scope} do
      # Ecto's `cast/3` normalizes empty strings to nil, so both branches
      # produce the same end state.
      transaction = transaction_fixture(scope, %{notes: "vorhanden"})
      assert {:ok, %{notes: nil}} = Transactions.update_transaction(transaction, %{notes: ""})

      transaction = transaction_fixture(scope, %{notes: "vorhanden 2", purpose: "p2"})
      assert {:ok, %{notes: nil}} = Transactions.update_transaction(transaction, %{notes: nil})
    end
  end

  describe "delete_transaction/1" do
    test "deletes the transaction", %{scope: scope} do
      transaction = transaction_fixture(scope)
      assert {:ok, %Transaction{}} = Transactions.delete_transaction(transaction)

      assert_raise Ecto.NoResultsError, fn ->
        Transactions.get_transaction!(scope, transaction.id)
      end
    end
  end

  describe "change_transaction/2" do
    test "returns a changeset", %{scope: scope} do
      transaction = transaction_fixture(scope)
      assert %Ecto.Changeset{} = Transactions.change_transaction(transaction)
    end
  end

  describe "find_or_create_group/1" do
    test "creates a new group when none exists with the given name", %{scope: scope} do
      assert {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Food & Dining")
      assert group.name == "Food & Dining"
      assert [^group] = Transactions.list_groups(scope)
    end

    test "returns the existing group when name already exists", %{scope: scope} do
      {:ok, first} = Transactions.find_or_create_group(scope.user.id, "Utilities")
      {:ok, second} = Transactions.find_or_create_group(scope.user.id, "Utilities")
      assert first.id == second.id
      assert length(Transactions.list_groups(scope)) == 1
    end
  end

  describe "list_groups/0" do
    test "returns groups sorted by name", %{scope: scope} do
      {:ok, _b} = Transactions.find_or_create_group(scope.user.id, "Beta")
      {:ok, _a} = Transactions.find_or_create_group(scope.user.id, "Alpha")
      {:ok, _c} = Transactions.find_or_create_group(scope.user.id, "Charlie")

      assert ["Alpha", "Beta", "Charlie"] = Enum.map(Transactions.list_groups(scope), & &1.name)
    end
  end

  describe "list_transactions/0 with groups" do
    test "preloads the group association", %{scope: scope} do
      group = group_fixture(scope, "Income")

      {:ok, t} =
        Transactions.create_transaction(
          scope,
          valid_transaction_attributes(%{group_id: group.id})
        )

      [loaded] = Transactions.list_transactions(scope)
      assert loaded.id == t.id
      assert loaded.group.id == group.id
      assert loaded.group.name == "Income"
    end
  end

  describe "list_transactions/1 filters" do
    test "filters by group_id", %{scope: scope} do
      food = group_fixture(scope, "Lebensmittel")
      _other = group_fixture(scope, "Sonstiges")

      a = transaction_fixture(scope, %{payee: "REWE", group_id: food.id})
      _b = transaction_fixture(scope, %{payee: "Strom"})

      assert [%{id: id}] = Transactions.list_transactions(scope, group_id: food.id)
      assert id == a.id
    end

    test "group_id: :none selects transactions without a category", %{scope: scope} do
      food = group_fixture(scope, "Lebensmittel")

      _a = transaction_fixture(scope, %{payee: "REWE", group_id: food.id})
      b = transaction_fixture(scope, %{payee: "Strom"})

      assert [%{id: id}] = Transactions.list_transactions(scope, group_id: :none)
      assert id == b.id
    end

    test "filters by from_date (inclusive)", %{scope: scope} do
      _a = transaction_fixture(scope, %{booking_date: ~D[2026-01-15]})
      b = transaction_fixture(scope, %{booking_date: ~D[2026-02-10]})
      c = transaction_fixture(scope, %{booking_date: ~D[2026-03-01]})

      results = Transactions.list_transactions(scope, from_date: ~D[2026-02-10])
      ids = Enum.map(results, & &1.id) |> Enum.sort()
      assert ids == Enum.sort([b.id, c.id])
    end

    test "filters by to_date (inclusive)", %{scope: scope} do
      a = transaction_fixture(scope, %{booking_date: ~D[2026-01-15]})
      b = transaction_fixture(scope, %{booking_date: ~D[2026-02-10]})
      _c = transaction_fixture(scope, %{booking_date: ~D[2026-03-01]})

      results = Transactions.list_transactions(scope, to_date: ~D[2026-02-10])
      ids = Enum.map(results, & &1.id) |> Enum.sort()
      assert ids == Enum.sort([a.id, b.id])
    end

    test "combines all three filters", %{scope: scope} do
      food = group_fixture(scope, "Lebensmittel")
      _other = group_fixture(scope, "Sonstiges")

      a = transaction_fixture(scope, %{group_id: food.id, booking_date: ~D[2026-02-15]})
      _b = transaction_fixture(scope, %{group_id: food.id, booking_date: ~D[2026-01-01]})
      _c = transaction_fixture(scope, %{booking_date: ~D[2026-02-15]})

      results =
        Transactions.list_transactions(scope,
          group_id: food.id,
          from_date: ~D[2026-02-01],
          to_date: ~D[2026-02-28]
        )

      assert [%{id: id}] = results
      assert id == a.id
    end

    test "no filters returns all (same as list_transactions/0)", %{scope: scope} do
      transaction_fixture(scope)
      transaction_fixture(scope)

      assert length(Transactions.list_transactions(scope)) == 2
      assert length(Transactions.list_transactions(scope, [])) == 2
    end

    test "nil filter values are ignored", %{scope: scope} do
      transaction_fixture(scope)

      assert length(
               Transactions.list_transactions(scope, group_id: nil, from_date: nil, to_date: nil)
             ) ==
               1
    end

    test "filters by search term matching payee", %{scope: scope} do
      a = transaction_fixture(scope, %{payee: "REWE Markt", purpose: "Einkauf"})
      _b = transaction_fixture(scope, %{payee: "Stadtwerke", purpose: "Strom"})

      assert [%{id: id}] = Transactions.list_transactions(scope, search: "rewe")
      assert id == a.id
    end

    test "search matches case-insensitively against payee, payer, OR purpose", %{scope: scope} do
      a = transaction_fixture(scope, %{payee: "Edeka", purpose: "irrelevant 1"})
      b = transaction_fixture(scope, %{payer: "Edeka Süd", purpose: "irrelevant 2"})
      c = transaction_fixture(scope, %{payee: "Random", purpose: "Edeka Rabatt"})
      _d = transaction_fixture(scope, %{payee: "REWE", purpose: "nada"})

      ids =
        Transactions.list_transactions(scope, search: "EDEKA")
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([a.id, b.id, c.id])
    end

    test "search matches IBAN field (needed for self-transfer click-through)", %{scope: scope} do
      a = transaction_fixture(scope, %{iban: "DE16200411110123456703", purpose: "self-transfer"})
      _b = transaction_fixture(scope, %{iban: "DE89370400440532013000", purpose: "netflix"})

      assert [%{id: id}] = Transactions.list_transactions(scope, search: "DE16200411110123456703")
      assert id == a.id

      # Partial IBAN match also works
      assert [%{id: id}] = Transactions.list_transactions(scope, search: "3456703")
      assert id == a.id
    end

    test "search ignores blank / nil terms", %{scope: scope} do
      transaction_fixture(scope)
      transaction_fixture(scope)

      assert length(Transactions.list_transactions(scope, search: nil)) == 2
      assert length(Transactions.list_transactions(scope, search: "")) == 2
      assert length(Transactions.list_transactions(scope, search: "   ")) == 2
    end

    test "filters by tag (exact membership)", %{scope: scope} do
      a =
        transaction_fixture(scope, %{payee: "A", purpose: "p1", tags: ["urlaub2026", "geschenk"]})

      b = transaction_fixture(scope, %{payee: "B", purpose: "p2", tags: ["urlaub2026"]})
      _c = transaction_fixture(scope, %{payee: "C", purpose: "p3", tags: ["büro"]})
      _d = transaction_fixture(scope, %{payee: "D", purpose: "p4"})

      ids =
        Transactions.list_transactions(scope, tag: "urlaub2026")
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([a.id, b.id])

      assert [%{id: only}] = Transactions.list_transactions(scope, tag: "geschenk")
      assert only == a.id

      assert Transactions.list_transactions(scope, tag: nil) |> length() == 4
      assert Transactions.list_transactions(scope, tag: "") |> length() == 4
    end

    test "search escapes LIKE wildcards so a literal % does not match all", %{scope: scope} do
      a = transaction_fixture(scope, %{payee: "100% Cotton"})
      _b = transaction_fixture(scope, %{payee: "REWE"})

      assert [%{id: id}] = Transactions.list_transactions(scope, search: "100%")
      assert id == a.id
    end
  end

  describe "bulk_set_group/2" do
    test "assigns the group to every transaction in the id list", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")
      a = transaction_fixture(scope)
      b = transaction_fixture(scope)
      c = transaction_fixture(scope)

      assert {:ok, {3, ^group}} = Transactions.bulk_set_group(scope, [a.id, b.id, c.id], group.id)

      assert Transactions.get_transaction!(scope, a.id).group_id == group.id
      assert Transactions.get_transaction!(scope, b.id).group_id == group.id
      assert Transactions.get_transaction!(scope, c.id).group_id == group.id
    end

    test "empty id list is a no-op (no broadcast, no DB hit)", %{scope: scope} do
      Transactions.subscribe(scope)
      assert {:ok, {0, nil}} = Transactions.bulk_set_group(scope, [], 999)
      refute_receive {:transactions_bulk_updated, _}, 50
    end

    test "unknown group_id returns :group_not_found", %{scope: scope} do
      a = transaction_fixture(scope)
      assert {:error, :group_not_found} = Transactions.bulk_set_group(scope, [a.id], -1)
    end

    test "broadcasts a single aggregate event with the count", %{scope: scope} do
      group = group_fixture(scope, "Versorger")
      a = transaction_fixture(scope)
      b = transaction_fixture(scope)

      Transactions.subscribe(scope)
      assert {:ok, {2, _}} = Transactions.bulk_set_group(scope, [a.id, b.id], group.id)

      assert_receive {:transactions_bulk_updated, 2}
    end
  end

  describe "label CRUD" do
    test "create_group/1 inserts a new group", %{scope: scope} do
      assert {:ok, group} = Transactions.create_group(scope, %{name: "Test"})
      assert group.name == "Test"
    end

    test "update_group/2 changes the name", %{scope: scope} do
      {:ok, group} = Transactions.create_group(scope, %{name: "A"})
      assert {:ok, updated} = Transactions.update_group(group, %{name: "B"})
      assert updated.name == "B"
    end

    test "delete_group/1 removes the group", %{scope: scope} do
      {:ok, group} = Transactions.create_group(scope, %{name: "Gone"})
      assert {:ok, _} = Transactions.delete_group(group)
      assert_raise Ecto.NoResultsError, fn -> Transactions.get_group!(scope, group.id) end
    end

    test "delete_group/1 queues the group's transactions for classification again", %{
      scope: scope
    } do
      {:ok, group} = Transactions.create_group(scope, %{name: "Gone"})
      transaction = transaction_fixture(scope)
      {:ok, manual} = Transactions.update_transaction(transaction, %{group_id: group.id})
      assert manual.category_source == "manual"

      assert {:ok, _} = Transactions.delete_group(group)

      reloaded = Transactions.get_transaction!(scope, manual.id)
      assert is_nil(reloaded.group_id)
      assert is_nil(reloaded.category_source)
      assert Enum.any?(Transactions.list_pending(), &(&1.id == manual.id))
    end

    test "seed_default_groups/1 seeds the default set for a user without groups", %{
      scope: scope
    } do
      assert :ok = Transactions.seed_default_groups(scope)

      names = scope |> Transactions.list_groups() |> Enum.map(& &1.name)
      assert "Lebensmittel" in names
      assert "Einkommen" in names
      # The fallback bucket is created on first use, not seeded.
      refute "Sonstiges" in names
    end

    test "seed_default_groups/1 leaves a user with existing groups untouched", %{scope: scope} do
      {:ok, _} = Transactions.create_group(scope, %{name: "Eigene"})

      assert :ok = Transactions.seed_default_groups(scope)

      assert scope |> Transactions.list_groups() |> Enum.map(& &1.name) == ["Eigene"]
    end
  end

  describe "expenses_by_group/2" do
    test "sums absolute amounts per group for negative bookings in range", %{scope: scope} do
      food = group_fixture(scope, "Lebensmittel")
      utilities = group_fixture(scope, "Versorger")

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-10.00",
        booking_date: ~D[2026-02-05]
      })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-25.50",
        booking_date: ~D[2026-02-20]
      })

      transaction_fixture(scope, %{
        group_id: utilities.id,
        amount: "-80.00",
        booking_date: ~D[2026-02-10]
      })

      rows = Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28])
      by_name = Map.new(rows, &{&1.name, &1.total})

      assert Decimal.equal?(by_name["Lebensmittel"], Decimal.new("35.50"))
      assert Decimal.equal?(by_name["Versorger"], Decimal.new("80.00"))
    end

    test "ignores positive amounts (Einnahmen)", %{scope: scope} do
      group = group_fixture(scope, "Einkommen")

      transaction_fixture(scope, %{
        group_id: group.id,
        amount: "2500.00",
        booking_date: ~D[2026-02-15]
      })

      assert Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28]) == []
    end

    test "buckets transactions without a group as Sonstiges", %{scope: scope} do
      transaction_fixture(scope, %{group_id: nil, amount: "-12.00", booking_date: ~D[2026-02-15]})
      transaction_fixture(scope, %{group_id: nil, amount: "-8.00", booking_date: ~D[2026-02-20]})

      [row] = Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28])
      assert row.name == "Sonstiges"
      assert is_nil(row.id)
      assert Decimal.equal?(row.total, Decimal.new("20.00"))
    end

    test "filters by date range (inclusive)", %{scope: scope} do
      group = group_fixture(scope, "Lebensmittel")

      transaction_fixture(scope, %{
        group_id: group.id,
        amount: "-1.00",
        booking_date: ~D[2026-01-31]
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        amount: "-5.00",
        booking_date: ~D[2026-02-01]
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        amount: "-7.00",
        booking_date: ~D[2026-02-28]
      })

      transaction_fixture(scope, %{
        group_id: group.id,
        amount: "-9.00",
        booking_date: ~D[2026-03-01]
      })

      [row] = Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28])
      assert Decimal.equal?(row.total, Decimal.new("12.00"))
    end

    test "returns rows sorted by total descending", %{scope: scope} do
      a = group_fixture(scope, "Klein")
      b = group_fixture(scope, "Groß")

      transaction_fixture(scope, %{group_id: a.id, amount: "-10.00", booking_date: ~D[2026-02-01]})

      transaction_fixture(scope, %{
        group_id: b.id,
        amount: "-100.00",
        booking_date: ~D[2026-02-01]
      })

      assert [%{name: "Groß"}, %{name: "Klein"}] =
               Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28])
    end
  end

  describe "top_counterparties/3" do
    test "aggregates by payee, descending by absolute spend, with counts", %{scope: scope} do
      transaction_fixture(scope, %{payee: "Edeka", amount: "-20.00", booking_date: ~D[2026-02-01]})

      transaction_fixture(scope, %{payee: "Edeka", amount: "-30.00", booking_date: ~D[2026-02-05]})

      transaction_fixture(scope, %{payee: "REWE", amount: "-15.00", booking_date: ~D[2026-02-10]})

      [first, second] = Transactions.top_counterparties(scope, ~D[2026-02-01], ~D[2026-02-28])

      assert first.counterparty == "Edeka"
      assert first.count == 2
      assert Decimal.equal?(first.total, Decimal.new("50.00"))

      assert second.counterparty == "REWE"
      assert second.count == 1
      assert Decimal.equal?(second.total, Decimal.new("15.00"))
    end

    test "falls back to payer when payee is NULL", %{scope: scope} do
      transaction_fixture(scope, %{
        payee: nil,
        payer: "Arbeitgeber",
        amount: "-10.00",
        booking_date: ~D[2026-02-15]
      })

      [%{counterparty: "Arbeitgeber"}] =
        Transactions.top_counterparties(scope, ~D[2026-02-01], ~D[2026-02-28])
    end

    test "excludes positive amounts (income) and date-out-of-range rows", %{scope: scope} do
      transaction_fixture(scope, %{
        payee: "Arbeitgeber",
        amount: "2500.00",
        booking_date: ~D[2026-02-15]
      })

      transaction_fixture(scope, %{
        payee: "Old",
        amount: "-100.00",
        booking_date: ~D[2026-01-15],
        purpose: "old"
      })

      assert [] = Transactions.top_counterparties(scope, ~D[2026-02-01], ~D[2026-02-28])
    end

    test "honors the :limit option", %{scope: scope} do
      for i <- 1..5 do
        transaction_fixture(scope, %{
          payee: "C#{i}",
          amount: "-#{i}.00",
          booking_date: ~D[2026-02-15],
          purpose: "p#{i}"
        })
      end

      assert length(
               Transactions.top_counterparties(scope, ~D[2026-02-01], ~D[2026-02-28], limit: 3)
             ) ==
               3
    end
  end

  describe "transfer and refund categories" do
    setup %{scope: scope} do
      bitcoin = group_fixture(scope, "Bitcoin")
      {:ok, bitcoin} = Transactions.update_group(bitcoin, %{transfer: true})
      shopping = group_fixture(scope, "Shopping")
      {:ok, shopping} = Transactions.update_group(shopping, %{net_refunds: true})
      salary = group_fixture(scope, "Gehalt")

      for {group, amount} <- [
            {bitcoin, "-500.00"},
            {bitcoin, "800.00"},
            {shopping, "-100.00"},
            {shopping, "30.00"},
            {salary, "2000.00"}
          ] do
        transaction_fixture(scope, %{
          group_id: group.id,
          amount: amount,
          booking_date: ~D[2026-02-10]
        })
      end

      %{from: ~D[2026-02-01], to: ~D[2026-02-28]}
    end

    test "transfers are neither income nor expenses, refunds lower the expenses",
         %{scope: scope, from: from, to: to} do
      assert Decimal.equal?(Transactions.income_total(scope, from, to), Decimal.new("2000.00"))
      assert Decimal.equal?(Transactions.expenses_total(scope, from, to), Decimal.new("70.00"))

      expenses = Map.new(Transactions.expenses_by_group(scope, from, to), &{&1.name, &1.total})
      income = Map.new(Transactions.income_by_group(scope, from, to), &{&1.name, &1.total})

      assert Map.keys(expenses) == ["Shopping"]
      assert Decimal.equal?(expenses["Shopping"], Decimal.new("70.00"))
      assert Map.keys(income) == ["Gehalt"]
    end

    test "the monthly cashflow follows the same rules", %{scope: scope, to: to} do
      assert [row] = Transactions.cashflow_by_month(scope, to, 1)
      assert Decimal.equal?(row.income, Decimal.new("2000.00"))
      assert Decimal.equal?(row.expenses, Decimal.new("70.00"))
    end

    test "transfers are no top counterparties", %{scope: scope, from: from, to: to} do
      totals = Enum.map(Transactions.top_counterparties(scope, from, to), & &1.total)
      assert Enum.all?(totals, &Decimal.equal?(&1, Decimal.new("100.00")))
    end
  end

  describe "cashflow_by_month/2" do
    test "buckets income vs expenses per month, sorted ascending", %{scope: scope} do
      transaction_fixture(scope, %{
        amount: "1000.00",
        booking_date: ~D[2026-02-15],
        purpose: "salary feb"
      })

      transaction_fixture(scope, %{
        amount: "-200.00",
        booking_date: ~D[2026-02-20],
        purpose: "rent feb"
      })

      transaction_fixture(scope, %{
        amount: "-50.00",
        booking_date: ~D[2026-02-22],
        purpose: "food feb"
      })

      transaction_fixture(scope, %{
        amount: "1100.00",
        booking_date: ~D[2026-03-15],
        purpose: "salary mar"
      })

      transaction_fixture(scope, %{
        amount: "-300.00",
        booking_date: ~D[2026-03-20],
        purpose: "rent mar"
      })

      [feb, mar] = Transactions.cashflow_by_month(scope, ~D[2026-03-31], 2)

      assert feb.month == ~D[2026-02-01]
      assert Decimal.equal?(feb.income, Decimal.new("1000.00"))
      assert Decimal.equal?(feb.expenses, Decimal.new("250.00"))
      assert Decimal.equal?(feb.net, Decimal.new("750.00"))

      assert mar.month == ~D[2026-03-01]
      assert Decimal.equal?(mar.income, Decimal.new("1100.00"))
      assert Decimal.equal?(mar.expenses, Decimal.new("300.00"))
      assert Decimal.equal?(mar.net, Decimal.new("800.00"))
    end

    test "omits months with no bookings (dense-filling is caller's job)", %{scope: scope} do
      transaction_fixture(scope, %{amount: "-10.00", booking_date: ~D[2026-03-15]})

      assert [%{month: ~D[2026-03-01]}] = Transactions.cashflow_by_month(scope, ~D[2026-03-31], 3)
    end
  end

  describe "count_split_transactions/2" do
    test "only counts the user's own transactions", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-100.00"})
      food = group_fixture(scope, "Food")

      {:ok, _remainder} =
        Transactions.split_transaction(tx, %{"amount" => "70,00", "group_id" => food.id})

      assert Transactions.count_split_transactions(scope, [tx.id]) == 1

      other = Scope.for_user(user_fixture())
      assert Transactions.count_split_transactions(other, [tx.id]) == 0
    end
  end

  describe "split_transaction/2" do
    test "turns the booking into a parent and creates a part plus remainder", %{scope: scope} do
      food = group_fixture(scope, "Food")

      tx =
        transaction_fixture(scope, %{
          amount: "-100.00",
          payee: "Edeka",
          purpose: "Einkauf",
          booking_date: ~D[2026-03-15]
        })

      assert {:ok, remainder} =
               Transactions.split_transaction(tx, %{"amount" => "70,00", "group_id" => food.id})

      parent = Repo.get!(Transaction, tx.id)
      assert parent.splitted == 1
      assert parent.split_key == parent.id
      assert Decimal.equal?(parent.amount, Decimal.new("-100.00"))

      assert remainder.splitted == 2
      assert remainder.split_key == parent.id
      assert Decimal.equal?(remainder.amount, Decimal.new("-30.00"))
      assert remainder.payee == "Edeka"
      assert remainder.booking_date == ~D[2026-03-15]

      parts = Transactions.list_parts(parent)
      assert length(parts) == 2

      part = Enum.find(parts, &(&1.id != remainder.id))
      assert Decimal.equal?(part.amount, Decimal.new("-70.00"))
      assert part.group_id == food.id
      assert part.category_source == "manual"
    end

    test "a second split reduces the remainder in place", %{scope: scope} do
      food = group_fixture(scope, "Food")
      drug = group_fixture(scope, "Drug")
      tx = transaction_fixture(scope, %{amount: "-100.00"})

      {:ok, remainder} =
        Transactions.split_transaction(tx, %{"amount" => "40.00", "group_id" => food.id})

      assert {:ok, remainder_again} =
               Transactions.split_transaction(remainder, %{
                 "amount" => "10.00",
                 "group_id" => drug.id
               })

      assert remainder_again.id == remainder.id
      assert Decimal.equal?(remainder_again.amount, Decimal.new("-50.00"))

      parts = Transactions.list_parts(Repo.get!(Transaction, tx.id))
      assert length(parts) == 3

      assert parts |> Enum.map(&Decimal.to_float(&1.amount)) |> Enum.sort() ==
               [-50.0, -40.0, -10.0]
    end

    test "splitting off the whole amount removes the remainder", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-100.00"})

      assert {:ok, nil} = Transactions.split_transaction(tx, %{"amount" => "100.00"})

      parent = Repo.get!(Transaction, tx.id)
      assert parent.splitted == 1
      assert [part] = Transactions.list_parts(parent)
      assert Decimal.equal?(part.amount, Decimal.new("-100.00"))
    end

    test "positive amounts split symmetrically", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "80.00"})

      assert {:ok, remainder} = Transactions.split_transaction(tx, %{"amount" => "30.00"})
      assert Decimal.equal?(remainder.amount, Decimal.new("50.00"))

      parent = Repo.get!(Transaction, tx.id)
      [part] = Enum.filter(Transactions.list_parts(parent), &(&1.id != remainder.id))
      assert Decimal.equal?(part.amount, Decimal.new("30.00"))
    end

    test "only booked transactions can be split", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00", status: "PDNG"})

      assert {:error, :pending_transaction} =
               Transactions.split_transaction(tx, %{"amount" => "5.00"})
    end

    test "a split parent is only a bracket", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00"})
      {:ok, _} = Transactions.split_transaction(tx, %{"amount" => "5.00"})
      parent = Repo.get!(Transaction, tx.id)

      assert {:error, :split_parent} =
               Transactions.split_transaction(parent, %{"amount" => "2.00"})
    end

    test "rejects zero, invalid and oversized amounts", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00"})

      assert {:error, :zero_amount} = Transactions.split_transaction(tx, %{"amount" => "0"})
      assert {:error, :invalid_amount} = Transactions.split_transaction(tx, %{"amount" => "abc"})
      assert {:error, :invalid_amount} = Transactions.split_transaction(tx, %{"amount" => ""})

      assert {:error, :amount_exceeds_remainder} =
               Transactions.split_transaction(tx, %{"amount" => "11.00"})
    end

    test "broadcasts after a split", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00"})
      Transactions.subscribe(scope)

      {:ok, _} = Transactions.split_transaction(tx, %{"amount" => "5.00"})
      assert_receive {:transactions_bulk_updated, 1}
    end
  end

  describe "split_vat/2" do
    test "separates the tax part and labels both sides", %{scope: scope} do
      tx =
        transaction_fixture(scope, %{
          amount: "-119.00",
          payee: "Shop",
          purpose: "Kauf"
        })

      assert {:ok, remainder} = Transactions.split_vat(tx, 19)

      assert Decimal.equal?(remainder.amount, Decimal.new("-100.00"))
      assert remainder.payee == "Shop (Netto)"
      assert remainder.purpose == "Kauf"

      parent = Repo.get!(Transaction, tx.id)
      [tax] = Enum.filter(Transactions.list_parts(parent), &(&1.id != remainder.id))
      assert Decimal.equal?(tax.amount, Decimal.new("-19.00"))
      assert tax.payee == "Shop (19% USt)"
      assert tax.purpose == "Kauf (brutto)"
    end

    test "rejects rates outside 1..99", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00"})
      assert {:error, :invalid_rate} = Transactions.split_vat(tx, 100)
    end
  end

  describe "merge_split/1" do
    test "removes the parts and restores the original booking", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-100.00"})
      {:ok, remainder} = Transactions.split_transaction(tx, %{"amount" => "30.00"})
      {:ok, _} = Transactions.split_transaction(remainder, %{"amount" => "1.00"})

      parent = Repo.get!(Transaction, tx.id)

      assert {:ok, merged} = Transactions.merge_split(parent)

      assert merged.splitted == 0
      assert merged.split_key == merged.id
      assert Decimal.equal?(merged.amount, Decimal.new("-100.00"))
      assert Transactions.list_parts(parent) == []
    end

    test "rejects transactions that are not split parents", %{scope: scope} do
      tx = transaction_fixture(scope, %{amount: "-10.00"})
      assert {:error, :not_a_split_parent} = Transactions.merge_split(tx)
    end
  end

  describe "expenses_by_group/2 with splits" do
    test "parts bucket into their own categories, the parent does not count", %{scope: scope} do
      food = group_fixture(scope, "Food")
      drug = group_fixture(scope, "Drug")
      everything = group_fixture(scope, "Everything")

      tx =
        transaction_fixture(scope, %{
          group_id: everything.id,
          amount: "-100.00",
          booking_date: ~D[2026-03-15],
          purpose: "supermarkt"
        })

      {:ok, remainder} =
        Transactions.split_transaction(tx, %{"amount" => "70.00", "group_id" => food.id})

      {:ok, nil} =
        Transactions.split_transaction(remainder, %{"amount" => "30.00", "group_id" => drug.id})

      rows = Transactions.expenses_by_group(scope, ~D[2026-03-01], ~D[2026-03-31])
      by_name = Map.new(rows, &{&1.name, &1.total})

      assert Decimal.equal?(by_name["Food"], Decimal.new("70.00"))
      assert Decimal.equal?(by_name["Drug"], Decimal.new("30.00"))
      refute Map.has_key?(by_name, "Everything")
    end

    test "un-split transactions still bucket into their group_id", %{scope: scope} do
      food = group_fixture(scope, "Food")

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-42.00",
        booking_date: ~D[2026-03-15]
      })

      rows = Transactions.expenses_by_group(scope, ~D[2026-03-01], ~D[2026-03-31])
      assert [%{name: "Food", total: total}] = rows
      assert Decimal.equal?(total, Decimal.new("42.00"))
    end
  end

  describe "bulk_set_group/2 with splits" do
    test "applies the category to the parts of a selected parent", %{scope: scope} do
      food = group_fixture(scope, "Food")
      transport = group_fixture(scope, "Transport")
      tx = transaction_fixture(scope, %{amount: "-100.00"})

      {:ok, remainder} =
        Transactions.split_transaction(tx, %{"amount" => "60.00", "group_id" => food.id})

      {:ok, nil} =
        Transactions.split_transaction(remainder, %{"amount" => "40.00", "group_id" => food.id})

      assert {:ok, {3, ^transport}} = Transactions.bulk_set_group(scope, [tx.id], transport.id)

      parent = Repo.get!(Transaction, tx.id)
      assert parent.group_id == transport.id
      assert Enum.all?(Transactions.list_parts(parent), &(&1.group_id == transport.id))
    end
  end

  describe "subscriptions with split transactions" do
    # Parts are the counted bookings, the parent is a bracket. A recurring
    # Edeka visit is therefore detected through its part amount.
    test "split parts feed subscription detection", %{scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        tx =
          transaction_fixture(scope, %{
            payee: "Edeka",
            amount: "-100.00",
            booking_date: Date.add(today, -i * 30),
            purpose: "edeka-#{i}"
          })

        {:ok, remainder} = Transactions.split_transaction(tx, %{"amount" => "70.00"})

        {:ok, nil} =
          Transactions.split_transaction(remainder, %{"amount" => "30.00", "payee" => "Pfand"})
      end

      assert sub =
               Enum.find(Transactions.detect_subscriptions(scope), &(&1.counterparty == "Edeka"))

      assert Decimal.equal?(sub.median_amount, Decimal.new("-70.00"))
    end
  end

  describe "list_transactions/2 with splits" do
    test "parts sort behind their parent and the split filter selects the set", %{scope: scope} do
      older = transaction_fixture(scope, %{booking_date: ~D[2026-01-10], purpose: "older"})

      parent =
        transaction_fixture(scope, %{
          booking_date: ~D[2026-01-15],
          purpose: "split",
          amount: "-100.00"
        })

      {:ok, remainder} = Transactions.split_transaction(parent, %{"amount" => "30.00"})
      part = Enum.find(Transactions.list_parts(parent), &(&1.id != remainder.id))

      assert Transactions.list_transactions(scope) |> Enum.map(& &1.id) ==
               [parent.id, remainder.id, part.id, older.id]

      assert Transactions.list_transactions(scope, splits: :counted) |> Enum.map(& &1.id) ==
               [remainder.id, part.id, older.id]

      assert Transactions.list_transactions(scope, splits: :top) |> Enum.map(& &1.id) ==
               [parent.id, older.id]
    end
  end

  describe "detect_subscriptions/1 reference date (stale-data fix)" do
    # When the user hasn't imported recent months, monthly subs would
    # naively look "cancelled" because their latest booking is >45 days
    # before today. We anchor the cancellation check on the dataset's
    # most recent booking instead.
    test "monthly sub stays :active even when last import is months ago", %{scope: scope} do
      # 4 monthly Netflix bookings, but the most recent is ~3 months in the past.
      # If we anchored on today, days_since_last would be ~90+ → :cancelled.
      # Anchored on the dataset's max booking_date (= the latest Netflix),
      # the gap is 0 → :active.
      base = ~D[2026-02-15]

      for i <- 0..3 do
        transaction_fixture(scope, %{
          payee: "Netflix",
          amount: "-9.99",
          booking_date: Date.add(base, -i * 30),
          purpose: "p#{i}"
        })
      end

      assert [sub] = Transactions.detect_subscriptions(scope)
      assert sub.status == :active
    end

    test "monthly sub IS :cancelled when other categories have newer bookings (stopped paying)",
         %{scope: scope} do
      # Netflix stopped in February; user kept importing through May
      # (other expenses still flow). McFit-like: stale relative to
      # the dataset, not relative to wall-clock.
      old = ~D[2026-02-15]
      recent = ~D[2026-05-15]

      for i <- 0..3 do
        transaction_fixture(scope, %{
          payee: "Netflix",
          amount: "-9.99",
          booking_date: Date.add(old, -i * 30),
          purpose: "n#{i}"
        })
      end

      # An anchor booking 3 months newer than the last Netflix
      transaction_fixture(scope, %{
        payee: "Stadtwerke",
        amount: "-80.00",
        booking_date: recent,
        purpose: "strom"
      })

      [sub] = Transactions.detect_subscriptions(scope)
      assert sub.counterparty == "Netflix"
      # last_seen = 2026-02-15, anchor = 2026-05-15 → 89 days gap > 45 threshold
      assert sub.status == :cancelled
    end

    test "falls back to today when no transactions exist", %{scope: scope} do
      # No transactions → detector is called with as_of = Date.utc_today
      # → empty list, no error
      assert Transactions.detect_subscriptions(scope) == []
    end
  end

  describe "latest_booking_date/0" do
    test "returns nil when there are no transactions", %{scope: scope} do
      assert Transactions.latest_booking_date(scope) == nil
    end

    test "returns the most recent booking_date", %{scope: scope} do
      transaction_fixture(scope, %{booking_date: ~D[2026-01-15]})
      transaction_fixture(scope, %{booking_date: ~D[2026-05-20], purpose: "newer"})
      transaction_fixture(scope, %{booking_date: ~D[2026-03-10], purpose: "middle"})

      assert Transactions.latest_booking_date(scope) == ~D[2026-05-20]
    end
  end

  describe "detect_subscriptions/1 self-transfer (IBAN projection)" do
    test "biweekly Dauerauftrag from joint to personal account is detected", %{scope: scope} do
      # Regression guard: the production query must include the iban field
      # in its select. Without it, the self-transfer detector in
      # SubscriptionDetector can't distinguish standing orders to different
      # accounts and bucketts everything under the user's own name.
      base = ~D[2026-04-21]

      for i <- 0..3 do
        transaction_fixture(scope, %{
          booking_date: Date.add(base, i * 14),
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703",
          amount: "-200.00",
          purpose: "Dauerauftrag ##{i}"
        })
      end

      assert [sub] = Transactions.detect_subscriptions(scope)
      assert sub.counterparty == "Eigenkonto · 6703"
      assert sub.cadence == :biweekly
      assert sub.direction == :expense
    end
  end

  describe "detect_subscriptions/1 own accounts" do
    test "a Dauerauftrag to an own account is detected without a payer name", %{scope: scope} do
      {:ok, _account} =
        Finance.Accounts.create_account(scope, %{
          name: "Trade Republic",
          iban: "DE52100123450123456702"
        })

      for date <- [~D[2026-09-01], ~D[2026-10-01], ~D[2026-11-02], ~D[2026-12-01]] do
        transaction_fixture(scope, %{
          booking_date: date,
          payer: nil,
          payee: "Jonas Hinrichs",
          iban: "DE52100123450123456702",
          amount: "-300.00",
          purpose: "Sparplan #{date}"
        })
      end

      assert [sub] = Transactions.detect_subscriptions(scope)
      assert sub.counterparty == "Eigenkonto · 6702"
      assert sub.cadence == :monthly
    end
  end

  describe "dismiss_subscription/2 + detect_subscriptions/1" do
    test "dismissed counterparties are excluded from detection", %{scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        transaction_fixture(scope, %{
          payee: "Netflix",
          amount: "-9.99",
          booking_date: Date.add(today, -i * 30),
          purpose: "p#{i}"
        })
      end

      # Before dismissal — Netflix is in the result
      assert [%{counterparty: "Netflix"}] = Transactions.detect_subscriptions(scope)

      # After dismissal — gone
      {:ok, _} = Transactions.dismiss_subscription(scope, "Netflix", "Test-Account")
      assert Transactions.detect_subscriptions(scope) == []
    end

    test "restoring a dismissed counterparty makes it surface again", %{scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        transaction_fixture(scope, %{
          payee: "GEZ",
          amount: "-55.08",
          booking_date: Date.add(today, -i * 91),
          purpose: "g#{i}"
        })
      end

      {:ok, _} = Transactions.dismiss_subscription(scope, "GEZ")
      assert Transactions.detect_subscriptions(scope) == []

      :ok = Transactions.restore_subscription(scope, "GEZ")
      assert [%{counterparty: "GEZ"}] = Transactions.detect_subscriptions(scope)
    end

    test "dismiss is idempotent — second call doesn't error", %{scope: scope} do
      assert {:ok, _} = Transactions.dismiss_subscription(scope, "X")
      assert {:ok, _} = Transactions.dismiss_subscription(scope, "X")
    end

    test "list_dismissed_subscriptions returns records sorted by counterparty", %{scope: scope} do
      {:ok, _} = Transactions.dismiss_subscription(scope, "Zeta")
      {:ok, _} = Transactions.dismiss_subscription(scope, "Alpha")

      assert [
               %{counterparty: "Alpha"},
               %{counterparty: "Zeta"}
             ] = Transactions.list_dismissed_subscriptions(scope)
    end
  end

  describe "expense_forecast_for_current_month/0" do
    test "returns days_elapsed, days_total, current spend, and forecast", %{scope: scope} do
      today = Date.utc_today()

      transaction_fixture(scope, %{
        amount: "-50.00",
        booking_date: Date.beginning_of_month(today)
      })

      result = Transactions.expense_forecast_for_current_month(scope)

      assert result.days_elapsed >= 1
      assert result.days_total in 28..31
      assert Decimal.equal?(result.current, Decimal.new("50.00"))
    end

    test "linear projection scales current spend to full-month estimate", %{scope: scope} do
      today = Date.utc_today()
      month_start = Date.beginning_of_month(today)

      # If we're on day N and have spent X, forecast ≈ X * days_total / N.
      transaction_fixture(scope, %{amount: "-100.00", booking_date: month_start})

      result = Transactions.expense_forecast_for_current_month(scope)

      case result.forecast do
        nil ->
          # Day 1 — surface no-forecast, that's expected behavior
          assert result.days_elapsed == 1

        forecast ->
          # Forecast should equal current × (days_total / days_elapsed)
          expected =
            Decimal.new("100.00")
            |> Decimal.mult(Decimal.new(result.days_total))
            |> Decimal.div(Decimal.new(result.days_elapsed))
            |> Decimal.round(2)

          assert Decimal.equal?(forecast, expected)
      end
    end

    test "zero spend → zero forecast (unless day 1)", %{scope: scope} do
      result = Transactions.expense_forecast_for_current_month(scope)

      case result.forecast do
        nil -> assert result.days_elapsed == 1
        f -> assert Decimal.equal?(f, Decimal.new(0))
      end
    end

    test "ignores positive amounts (income) — only negatives contribute", %{scope: scope} do
      today = Date.utc_today()
      transaction_fixture(scope, %{amount: "1000.00", booking_date: today})

      result = Transactions.expense_forecast_for_current_month(scope)
      assert Decimal.equal?(result.current, Decimal.new(0))
    end
  end

  describe "detect_anomalies/0" do
    test "flags a category whose last-complete-month spend exceeds 3-month baseline by >30%", %{
      scope: scope
    } do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, food} = Transactions.create_group(scope, %{name: "Lebensmittel"})

      # Baseline: 3 months of ~€100 spend
      for m <- 0..2 do
        date = Date.shift(baseline_start, month: m, day: 14)

        transaction_fixture(scope, %{
          group_id: food.id,
          amount: "-100.00",
          booking_date: date,
          purpose: "baseline-#{m}"
        })
      end

      # Comparison month: €160 spend (+60% → :high)
      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-160.00",
        booking_date: Date.add(comparison_month, 14),
        purpose: "comparison"
      })

      assert [a] = Transactions.detect_anomalies(scope)
      assert a.group.name == "Lebensmittel"
      assert a.severity == :high
      assert a.delta_pct == 60.0
      assert a.comparison_month == comparison_month
    end

    test "returns empty list when there are no anomalies", %{scope: scope} do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, food} = Transactions.create_group(scope, %{name: "Lebensmittel"})

      # Stable €100 every month
      for m <- 0..3 do
        date = Date.shift(baseline_start, month: m, day: 14)

        transaction_fixture(scope, %{
          group_id: food.id,
          amount: "-100.00",
          booking_date: date,
          purpose: "stable-#{m}"
        })
      end

      assert Transactions.detect_anomalies(scope) == []
    end

    test "ignores current (in-progress) month — only the last complete month matters", %{
      scope: scope
    } do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, food} = Transactions.create_group(scope, %{name: "Food"})

      # 3 baseline months at €100 each, last complete month also €100 (no anomaly)
      for m <- 0..3 do
        date = Date.shift(baseline_start, month: m, day: 14)

        transaction_fixture(scope, %{
          group_id: food.id,
          amount: "-100.00",
          booking_date: date,
          purpose: "stable-#{m}"
        })
      end

      # Huge spend in current (in-progress) month — must NOT trigger an alert
      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-9999.00",
        booking_date: today,
        purpose: "current"
      })

      assert Transactions.detect_anomalies(scope) == []
    end

    test "returns empty list when no history exists at all", %{scope: scope} do
      assert Transactions.detect_anomalies(scope) == []
    end

    test "ignores positive (income) bookings when computing spend", %{scope: scope} do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, salary} = Transactions.create_group(scope, %{name: "Einkommen"})

      # 3 baseline months of income (positive amounts) + comparison income spike
      for m <- 0..3 do
        amount = if m == 3, do: "9999.00", else: "2500.00"
        date = Date.shift(baseline_start, month: m, day: 1)

        transaction_fixture(scope, %{
          group_id: salary.id,
          amount: amount,
          booking_date: date,
          purpose: "salary-#{m}"
        })
      end

      # No anomaly — only expenses (amount < 0) are considered
      assert Transactions.detect_anomalies(scope) == []
    end
  end

  describe "budgets_with_current_spend/0" do
    test "returns groups with a budget plus their current-month spend", %{scope: scope} do
      today = Date.utc_today()
      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "200.00"})
      {:ok, _no_budget} = Transactions.create_group(scope, %{name: "NoBudget"})

      transaction_fixture(scope, %{group_id: food.id, amount: "-50.00", booking_date: today})
      transaction_fixture(scope, %{group_id: food.id, amount: "-30.00", booking_date: today})

      assert [%{group: g, budget_amount: limit, current_spend: spend, progress_pct: pct}] =
               Transactions.budgets_with_current_spend(scope)

      assert g.name == "Food"
      assert Decimal.equal?(limit, Decimal.new("200.00"))
      assert Decimal.equal?(spend, Decimal.new("80.00"))
      assert pct == 40.0
    end

    test "ignores positive-amount bookings (income) when summing spend", %{scope: scope} do
      today = Date.utc_today()
      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "200.00"})

      transaction_fixture(scope, %{group_id: food.id, amount: "-50.00", booking_date: today})
      transaction_fixture(scope, %{group_id: food.id, amount: "500.00", booking_date: today})

      [%{current_spend: spend}] = Transactions.budgets_with_current_spend(scope)
      assert Decimal.equal?(spend, Decimal.new("50.00"))
    end

    test "ignores bookings outside the current calendar month", %{scope: scope} do
      today = Date.utc_today()
      last_month = Date.shift(today, month: -1) |> Date.beginning_of_month()

      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "200.00"})

      transaction_fixture(scope, %{group_id: food.id, amount: "-50.00", booking_date: today})

      transaction_fixture(scope, %{group_id: food.id, amount: "-999.00", booking_date: last_month})

      [%{current_spend: spend}] = Transactions.budgets_with_current_spend(scope)
      assert Decimal.equal?(spend, Decimal.new("50.00"))
    end

    test "sorts results by progress_pct descending (most-stretched first)", %{scope: scope} do
      today = Date.utc_today()
      {:ok, a} = Transactions.create_group(scope, %{name: "A", budget_amount: "100.00"})
      {:ok, b} = Transactions.create_group(scope, %{name: "B", budget_amount: "100.00"})

      transaction_fixture(scope, %{group_id: a.id, amount: "-10.00", booking_date: today})
      transaction_fixture(scope, %{group_id: b.id, amount: "-80.00", booking_date: today})

      [first, second] = Transactions.budgets_with_current_spend(scope)
      assert first.group.name == "B"
      assert first.progress_pct == 80.0
      assert second.group.name == "A"
      assert second.progress_pct == 10.0
    end

    test "groups without bookings show 0% progress", %{scope: scope} do
      {:ok, _food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "200.00"})

      [%{progress_pct: pct, current_spend: spend}] =
        Transactions.budgets_with_current_spend(scope)

      assert pct == 0.0
      assert Decimal.equal?(spend, Decimal.new(0))
    end

    test "budget_amount = 0 does not divide by zero", %{scope: scope} do
      today = Date.utc_today()
      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "0"})
      transaction_fixture(scope, %{group_id: food.id, amount: "-5.00", booking_date: today})

      [%{progress_pct: pct}] = Transactions.budgets_with_current_spend(scope)
      assert pct == 0.0
    end

    test "returns empty list when no groups have a budget", %{scope: scope} do
      {:ok, _} = Transactions.create_group(scope, %{name: "NoBudget"})
      assert Transactions.budgets_with_current_spend(scope) == []
    end

    test "quarterly budgets count the whole quarter", %{scope: scope} do
      today = Date.utc_today()
      {quarter_start, _quarter_end} = TransactionGroup.budget_period("quarterly", today)

      {:ok, food} =
        Transactions.create_group(scope, %{
          name: "Food",
          budget_amount: "300.00",
          budget_interval: "quarterly"
        })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: quarter_start
      })

      # One day before the quarter does not count.
      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-50.00",
        booking_date: Date.add(quarter_start, -1)
      })

      assert [%{budget_interval: "quarterly", period_start: ^quarter_start, current_spend: spend}] =
               Transactions.budgets_with_current_spend(scope, today: today)

      assert Decimal.equal?(spend, Decimal.new("100.00"))
    end

    test "yearly budgets count the calendar year", %{scope: scope} do
      today = Date.utc_today()
      {year_start, _year_end} = TransactionGroup.budget_period("yearly", today)

      {:ok, food} =
        Transactions.create_group(scope, %{
          name: "Food",
          budget_amount: "1200.00",
          budget_interval: "yearly"
        })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: year_start
      })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-999.00",
        booking_date: Date.add(year_start, -1)
      })

      assert [%{budget_interval: "yearly", period_start: ^year_start, current_spend: spend}] =
               Transactions.budgets_with_current_spend(scope, today: today)

      assert Decimal.equal?(spend, Decimal.new("100.00"))
    end

    test "apply_to_account limits the budget to one account", %{scope: scope} do
      today = Date.utc_today()

      {:ok, account} =
        Accounts.create_account(scope, %{name: "Gemeinsam", iban: "DE89370400440532013000"})

      {:ok, other} =
        Accounts.create_account(scope, %{name: "Privat", iban: "DE02120300000000202051"})

      {:ok, food} =
        Transactions.create_group(scope, %{
          name: "Food",
          budget_amount: "200.00",
          apply_to_account_id: account.id
        })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-50.00",
        booking_date: today,
        account_id: account.id
      })

      transaction_fixture(scope, %{
        group_id: food.id,
        amount: "-70.00",
        booking_date: today,
        account_id: other.id
      })

      assert [%{current_spend: spend}] =
               Transactions.budgets_with_current_spend(scope, today: today)

      assert Decimal.equal?(spend, Decimal.new("50.00"))
    end
  end

  describe "TransactionGroup.budget_period/2" do
    test "returns the containing month, quarter and year" do
      assert TransactionGroup.budget_period("monthly", ~D[2026-11-15]) ==
               {~D[2026-11-01], ~D[2026-11-30]}

      assert TransactionGroup.budget_period("quarterly", ~D[2026-11-15]) ==
               {~D[2026-10-01], ~D[2026-12-31]}

      assert TransactionGroup.budget_period("quarterly", ~D[2026-02-10]) ==
               {~D[2026-01-01], ~D[2026-03-31]}

      assert TransactionGroup.budget_period("yearly", ~D[2026-11-15]) ==
               {~D[2026-01-01], ~D[2026-12-31]}
    end
  end

  describe "TransactionGroup changeset with budget_amount" do
    test "accepts a non-negative budget_amount", %{scope: scope} do
      assert {:ok, group} =
               Transactions.create_group(scope, %{name: "Food", budget_amount: "100.50"})

      assert Decimal.equal?(group.budget_amount, Decimal.new("100.50"))
    end

    test "rejects a negative budget_amount", %{scope: scope} do
      assert {:error, changeset} =
               Transactions.create_group(scope, %{name: "Food", budget_amount: "-10"})

      assert %{budget_amount: [_msg]} = errors_on(changeset)
    end

    test "budget_amount is optional", %{scope: scope} do
      assert {:ok, group} = Transactions.create_group(scope, %{name: "Food"})
      assert is_nil(group.budget_amount)
    end

    test "accepts a quarterly budget", %{scope: scope} do
      assert {:ok, group} =
               Transactions.create_group(scope, %{
                 name: "Food",
                 budget_amount: "300",
                 budget_interval: "quarterly"
               })

      assert group.budget_interval == "quarterly"
    end

    test "rejects an unknown budget interval", %{scope: scope} do
      assert {:error, changeset} =
               Transactions.create_group(scope, %{name: "Food", budget_interval: "weekly"})

      assert %{budget_interval: [_msg]} = errors_on(changeset)
    end

    test "accepts a color with or without the leading hash", %{scope: scope} do
      assert {:ok, group} = Transactions.create_group(scope, %{name: "Food", color: "4f46e5"})
      assert group.color == "#4f46e5"
    end

    test "rejects an invalid color", %{scope: scope} do
      assert {:error, changeset} = Transactions.create_group(scope, %{name: "Food", color: "red"})
      assert %{color: [_msg]} = errors_on(changeset)
    end

    test "rejects another user's account as budget scope", %{scope: scope} do
      other = Scope.for_user(user_fixture())

      {:ok, account} =
        Accounts.create_account(other, %{name: "Fremd", iban: "DE02120300000000202051"})

      assert {:error, changeset} =
               Transactions.create_group(scope, %{
                 name: "Food",
                 apply_to_account_id: account.id
               })

      assert %{apply_to_account_id: ["ist kein eigenes Konto"]} = errors_on(changeset)
    end
  end

  describe "detect_subscriptions/1" do
    test "detects a monthly subscription end-to-end (DB + detector)", %{scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        transaction_fixture(scope, %{
          payee: "Netflix",
          amount: "-9.99",
          booking_date: Date.add(today, -i * 30),
          purpose: "abo-#{i}"
        })
      end

      assert [sub] = Transactions.detect_subscriptions(scope)
      assert sub.counterparty == "Netflix"
      assert sub.cadence == :monthly
      assert sub.occurrences == 4
      assert Decimal.equal?(sub.median_amount, Decimal.new("-9.99"))
    end

    test "respects the :lookback_months option", %{scope: scope} do
      today = Date.utc_today()
      # 24-month-old subscription — outside default 18-month lookback
      for i <- 0..2 do
        transaction_fixture(scope, %{
          payee: "OldSub",
          amount: "-10.00",
          booking_date: Date.add(today, -(24 * 30) - i * 30),
          purpose: "old-#{i}"
        })
      end

      # Default lookback (18 months) — misses it
      assert Transactions.detect_subscriptions(scope) == []

      # Wider lookback — finds it
      assert [_] = Transactions.detect_subscriptions(scope, lookback_months: 36)
    end

    test "returns empty list when no recurring patterns present", %{scope: scope} do
      transaction_fixture(scope, %{payee: "OneOff", amount: "-10.00"})
      assert Transactions.detect_subscriptions(scope) == []
    end
  end

  describe "expenses_total/2 and income_total/2" do
    test "expenses_total sums absolute values of negative bookings only", %{scope: scope} do
      transaction_fixture(scope, %{amount: "-10.50", booking_date: ~D[2026-02-15]})
      transaction_fixture(scope, %{amount: "-20.00", booking_date: ~D[2026-02-20]})
      transaction_fixture(scope, %{amount: "100.00", booking_date: ~D[2026-02-22]})

      assert Decimal.equal?(
               Transactions.expenses_total(scope, ~D[2026-02-01], ~D[2026-02-28]),
               Decimal.new("30.50")
             )
    end

    test "income_total sums positive bookings only", %{scope: scope} do
      transaction_fixture(scope, %{amount: "1000.00", booking_date: ~D[2026-02-15]})
      transaction_fixture(scope, %{amount: "500.00", booking_date: ~D[2026-02-20]})
      transaction_fixture(scope, %{amount: "-99.00", booking_date: ~D[2026-02-22]})

      assert Decimal.equal?(
               Transactions.income_total(scope, ~D[2026-02-01], ~D[2026-02-28]),
               Decimal.new("1500.00")
             )
    end

    test "both return Decimal.new(0) when no rows match", %{scope: scope} do
      assert Decimal.equal?(
               Transactions.expenses_total(scope, ~D[2026-02-01], ~D[2026-02-28]),
               Decimal.new(0)
             )

      assert Decimal.equal?(
               Transactions.income_total(scope, ~D[2026-02-01], ~D[2026-02-28]),
               Decimal.new(0)
             )
    end

    # SQLite has no exact decimal type: :decimal columns are REAL, so SUM()
    # runs through binary floating point (0.1 + 0.2 = 0.30000000000000004).
    # money_sum/1 rounds inside SQL, which has to survive a longer tail.
    test "sums stay exact instead of accumulating float artefacts", %{scope: scope} do
      rows =
        for amount <- ["-0.10", "-0.20"] ++ List.duplicate("-1234.56", 50) do
          %{
            amount: amount,
            booking_date: ~D[2026-04-10],
            value_date: ~D[2026-04-10],
            payee: "Float-Test",
            purpose: System.unique_integer([:positive]) |> Integer.to_string()
          }
        end

      Enum.each(rows, &transaction_fixture(scope, &1))

      expected =
        Decimal.add(Decimal.new("0.30"), Decimal.mult(Decimal.new("1234.56"), Decimal.new(50)))

      assert Decimal.equal?(
               Transactions.expenses_total(scope, ~D[2026-04-01], ~D[2026-04-30]),
               expected
             )
    end
  end

  describe "currency separation" do
    test "aggregates are formed per currency and never converted", %{scope: scope} do
      food = group_fixture(scope, "Food")
      {:ok, food} = Transactions.update_group(food, %{currency: "USD"})

      transaction_fixture(scope, %{
        amount: "-10.00",
        currency: "EUR",
        group_id: food.id,
        booking_date: ~D[2026-02-10]
      })

      transaction_fixture(scope, %{
        amount: "-20.00",
        currency: "USD",
        group_id: food.id,
        booking_date: ~D[2026-02-11]
      })

      transaction_fixture(scope, %{
        amount: "5.00",
        currency: "USD",
        booking_date: ~D[2026-02-12]
      })

      assert Decimal.equal?(
               Transactions.expenses_total(scope, ~D[2026-02-01], ~D[2026-02-28]),
               Decimal.new("10.00")
             )

      assert Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28]) == []

      assert Decimal.equal?(
               Transactions.expenses_total(scope, ~D[2026-02-01], ~D[2026-02-28],
                 currency: "USD"
               ),
               Decimal.new("20.00")
             )

      assert Decimal.equal?(
               Transactions.income_total(scope, ~D[2026-02-01], ~D[2026-02-28], currency: "USD"),
               Decimal.new("5.00")
             )

      assert [%{name: "Food", total: total}] =
               Transactions.expenses_by_group(scope, ~D[2026-02-01], ~D[2026-02-28],
                 currency: "USD"
               )

      assert Decimal.equal?(total, Decimal.new("20.00"))

      assert [%{expenses: expenses}] =
               Transactions.cashflow_by_month(scope, ~D[2026-02-28], 1, currency: "USD")

      assert Decimal.equal?(expenses, Decimal.new("20.00"))
    end

    test "budgets only count their own currency", %{scope: scope} do
      {:ok, group} =
        scope.user.id
        |> Transactions.find_or_create_group("Reisen")
        |> then(fn {:ok, group} ->
          Transactions.update_group(group, %{budget_amount: "100", currency: "USD"})
        end)

      transaction_fixture(scope, %{
        amount: "-30.00",
        currency: "EUR",
        group_id: group.id,
        booking_date: Date.utc_today()
      })

      transaction_fixture(scope, %{
        amount: "-40.00",
        currency: "USD",
        group_id: group.id,
        booking_date: Date.utc_today()
      })

      assert [%{current_spend: spend}] = Transactions.budgets_with_current_spend(scope)
      assert Decimal.equal?(spend, Decimal.new("40.00"))
    end
  end

  describe "Transaction.fx_note/1" do
    test "renders the original amount and the derived rate" do
      note =
        Transaction.fx_note(%{
          amount: Decimal.new("-50.00"),
          original_amount: Decimal.new("54.06"),
          original_currency: "USD"
        })

      assert note == "Originalbetrag: 54,06 USD, Wechselkurs: 1,0812"
    end

    test "prefers the stored rate and omits rates 0, 1 and -1" do
      assert Transaction.fx_note(%{
               amount: Decimal.new("-50.00"),
               original_amount: Decimal.new("54.06"),
               original_currency: "USD",
               exchange_rate: Decimal.new("1.05")
             }) == "Originalbetrag: 54,06 USD, Wechselkurs: 1,05"

      assert Transaction.fx_note(%{
               amount: Decimal.new("-50.00"),
               original_amount: Decimal.new("60.00"),
               original_currency: "USD",
               exchange_rate: Decimal.new("1")
             }) == "Originalbetrag: 60,00 USD"

      assert Transaction.fx_note(%{
               amount: Decimal.new("-50.00"),
               original_amount: Decimal.new("60.00"),
               original_currency: "USD",
               exchange_rate: Decimal.new("0")
             }) == nil
    end

    test "returns nil without an original amount or for equal amounts" do
      assert Transaction.fx_note(%{amount: Decimal.new("-10.00"), original_amount: nil}) == nil

      assert Transaction.fx_note(%{
               amount: Decimal.new("-10.00"),
               original_amount: Decimal.new("10.00"),
               original_currency: "USD"
             }) == nil
    end
  end

  describe "checkmarks" do
    test "new transactions start unchecked", %{scope: scope} do
      refute transaction_fixture(scope).checked
    end

    test "set_checked/3 sets and clears the checkmark and broadcasts", %{scope: scope} do
      Transactions.subscribe(scope)
      tx = transaction_fixture(scope)

      assert {:ok, checked} = Transactions.set_checked(scope, tx, true)
      assert checked.checked
      assert_receive {:transaction_updated, %{id: id, checked: true}} when id == tx.id

      assert {:ok, unchecked} = Transactions.set_checked(scope, checked, false)
      refute unchecked.checked
    end

    test "set_checked/3 refuses another user's transaction", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      foreign = transaction_fixture(other)

      assert {:error, :not_found} = Transactions.set_checked(scope, foreign, true)
      refute Repo.get!(Transaction, foreign.id).checked
    end

    test "bulk_set_checked/3 only touches the user's own transactions", %{scope: scope} do
      Transactions.subscribe(scope)
      a = transaction_fixture(scope)
      b = transaction_fixture(scope)
      foreign = transaction_fixture(Finance.AccountsFixtures.user_scope_fixture())

      assert {:ok, 2} = Transactions.bulk_set_checked(scope, [a.id, b.id, foreign.id], true)
      assert_receive {:transactions_bulk_updated, 2}

      assert Repo.get!(Transaction, a.id).checked
      assert Repo.get!(Transaction, b.id).checked
      refute Repo.get!(Transaction, foreign.id).checked
    end

    test "list_transactions/2 with unchecked: true and count_unchecked/1", %{scope: scope} do
      open = transaction_fixture(scope)
      done = transaction_fixture(scope)
      {:ok, _} = Transactions.set_checked(scope, done, true)

      assert [%{id: id}] = Transactions.list_transactions(scope, unchecked: true)
      assert id == open.id
      assert length(Transactions.list_transactions(scope, unchecked: false)) == 2
      assert Transactions.count_unchecked(scope) == 1
    end
  end

  describe "set_group/2" do
    test "assigns the given group and broadcasts", %{scope: scope} do
      Transactions.subscribe(scope)
      transaction = transaction_fixture(scope)
      group = group_fixture(scope, "Lebensmittel")

      assert {:ok, updated} = Transactions.set_group(scope, transaction, group.id)
      assert updated.group_id == group.id
      assert updated.group.name == "Lebensmittel"

      assert_receive {:transaction_updated, %{group: %{name: "Lebensmittel"}}}
    end

    test "switches the group on an already-classified transaction", %{scope: scope} do
      transaction = transaction_fixture(scope)
      first = group_fixture(scope, "Lebensmittel")
      second = group_fixture(scope, "Versorger")

      {:ok, _} = Transactions.set_group(scope, transaction, first.id)
      {:ok, switched} = Transactions.set_group(scope, transaction, second.id)

      assert switched.group_id == second.id
    end

    test "returns :group_not_found for an unknown id", %{scope: scope} do
      transaction = transaction_fixture(scope)
      assert {:error, :group_not_found} = Transactions.set_group(scope, transaction, -1)
    end
  end

  describe "reclassify/1 — fallback handling" do
    # Regression: an unclassifiable row used to return `:skip`, which made
    # `ClassifyPending` halt the whole queue. With ORDER BY id ASC and
    # `list_pending(limit: 1)`, the same row would be picked over and over,
    # leaving the import banner stuck at the original pending count.
    test "empty text → routes to Sonstiges (no :skip)", %{scope: scope} do
      tx =
        transaction_fixture(scope, %{
          payee: nil,
          payer: nil,
          purpose: nil,
          amount: "-10.00"
        })

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group.name == "Sonstiges"
    end

    test "no matching rule → routes to Sonstiges", %{scope: scope} do
      tx =
        transaction_fixture(scope, %{
          payee: "REWE",
          purpose: "Einkauf",
          amount: "-23.50"
        })

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group.name == "Sonstiges"
    end

    test "positive amount without a matching rule → routes to Sonstiges", %{scope: scope} do
      tx = transaction_fixture(scope, %{payee: "ACME", amount: "2500.00"})

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group.name == "Sonstiges"
    end
  end

  describe "reclassify/1 — transfers between own accounts" do
    setup %{scope: scope} do
      {:ok, _} = Accounts.create_account(scope, %{name: "Giro", iban: "DE89370400440532013000"})

      {:ok, _} =
        Accounts.create_account(scope, %{name: "Tagesgeld", iban: "DE02120300000000202051"})

      :ok
    end

    test "a booking to an own IBAN without a matching rule lands in a transfer category",
         %{scope: scope} do
      # Spaces and lower case in the booking's IBAN must not hide the match.
      tx = transaction_fixture(scope, %{iban: "de02 1203 0000 0000 2020 51", amount: "-500.00"})

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group.name == "Umbuchung"
      assert reloaded.group.transfer
    end

    test "a matching rule wins over the own-account fallback", %{scope: scope} do
      etf = group_fixture(scope, "ETF")

      {:ok, _} =
        Transactions.create_rule(scope, %{
          name: "Sparplan",
          expression: "purpose:Sparplan",
          group_id: etf.id
        })

      tx =
        transaction_fixture(scope, %{
          iban: "DE02120300000000202051",
          purpose: "Sparplan",
          amount: "-100.00"
        })

      assert :ok = Transactions.reclassify(tx)
      assert Repo.get!(Transaction, tx.id).group_id == etf.id
    end

    test "an existing Umbuchung category keeps its own settings", %{scope: scope} do
      existing = group_fixture(scope, "Umbuchung")
      refute existing.transfer

      tx = transaction_fixture(scope, %{iban: "DE89370400440532013000", amount: "200.00"})

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group_id == existing.id
      refute reloaded.group.transfer
    end

    test "a foreign IBAN still falls back to Sonstiges", %{scope: scope} do
      tx = transaction_fixture(scope, %{iban: "DE75512108001245126199", amount: "-30.00"})

      assert :ok = Transactions.reclassify(tx)

      reloaded = Repo.get!(Transaction, tx.id) |> Repo.preload(:group)
      assert reloaded.group.name == "Sonstiges"
    end

    test "another user's IBAN is not an own account", %{scope: scope} do
      other = user_scope_fixture()
      {:ok, _} = Accounts.create_account(other, %{name: "Fremd", iban: "DE75512108001245126199"})

      tx = transaction_fixture(scope, %{iban: "DE75512108001245126199", amount: "-30.00"})

      assert :ok = Transactions.reclassify(tx)
      assert (Repo.get!(Transaction, tx.id) |> Repo.preload(:group)).group.name == "Sonstiges"
    end
  end

  describe "list_transactions/2 keyset pagination" do
    test "before returns the rows after the cursor in list order", %{scope: scope} do
      older = transaction_fixture(scope, %{booking_date: ~D[2026-01-10], purpose: "a"})
      same_day_1 = transaction_fixture(scope, %{booking_date: ~D[2026-01-15], purpose: "b"})
      same_day_2 = transaction_fixture(scope, %{booking_date: ~D[2026-01-15], purpose: "c"})
      newer = transaction_fixture(scope, %{booking_date: ~D[2026-01-20], purpose: "d"})

      ids = fn opts -> scope |> Transactions.list_transactions(opts) |> Enum.map(& &1.id) end

      assert ids.(limit: 2) == [newer.id, same_day_2.id]

      assert ids.(
               before:
                 {same_day_2.booking_date, same_day_2.split_key || same_day_2.id, same_day_2.id}
             ) ==
               [same_day_1.id, older.id]

      assert ids.(before: {older.booking_date, older.split_key || older.id, older.id}) == []
    end
  end

  describe "list_transactions/2 with account group, amount and status filters" do
    test "account_group_id includes accounts of subgroups", %{scope: scope} do
      {:ok, parent} = Finance.AccountGroups.create(scope, %{name: "Privat"})
      {:ok, child} = Finance.AccountGroups.create(scope, %{name: "Banken", parent_id: parent.id})
      {:ok, other} = Finance.AccountGroups.create(scope, %{name: "Firma"})

      {:ok, in_child} =
        Accounts.create_account(scope, %{name: "Giro", account_group_id: child.id})

      {:ok, in_other} =
        Accounts.create_account(scope, %{name: "Geschäft", account_group_id: other.id})

      inside = transaction_fixture(scope, %{account_id: in_child.id})
      _outside = transaction_fixture(scope, %{account_id: in_other.id})
      _no_account = transaction_fixture(scope)

      assert [%{id: id}] = Transactions.list_transactions(scope, account_group_id: parent.id)
      assert id == inside.id
    end

    test "min_amount and max_amount compare the absolute amount", %{scope: scope} do
      small = transaction_fixture(scope, %{amount: Decimal.new("-20.00")})
      expense = transaction_fixture(scope, %{amount: Decimal.new("-150.00")})
      income = transaction_fixture(scope, %{amount: Decimal.new("150.00")})
      big = transaction_fixture(scope, %{amount: Decimal.new("-900.00")})

      ids = fn opts -> scope |> Transactions.list_transactions(opts) |> Enum.map(& &1.id) end

      assert Enum.sort(ids.(min_amount: Decimal.new("100"), max_amount: Decimal.new("500"))) ==
               Enum.sort([expense.id, income.id])

      assert ids.(max_amount: Decimal.new("20")) == [small.id]
      assert big.id in ids.(min_amount: Decimal.new("900"))
    end

    test "status separates booked from pending bookings", %{scope: scope} do
      booked = transaction_fixture(scope, %{status: "BOOK"})
      german_booked = transaction_fixture(scope, %{status: "Gebucht"})
      no_status = transaction_fixture(scope, %{status: nil})
      pending = transaction_fixture(scope, %{status: "PDNG"})
      german_pending = transaction_fixture(scope, %{status: "Vorgemerkt"})

      ids = fn status ->
        scope
        |> Transactions.list_transactions(status: status)
        |> Enum.map(& &1.id)
        |> Enum.sort()
      end

      assert ids.(:booked) == Enum.sort([booked.id, german_booked.id, no_status.id])
      assert ids.(:pending) == Enum.sort([pending.id, german_pending.id])
    end
  end
end
