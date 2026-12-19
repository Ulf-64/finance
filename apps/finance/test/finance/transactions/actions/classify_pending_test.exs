defmodule Finance.Transactions.Actions.ClassifyPendingTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Transactions
  alias Finance.Transactions.Actions.ClassifyPending

  # Single-row action: invoke until `done: true` to drain the queue.
  defp drain do
    case ClassifyPending.run(%{}, %{}) do
      {:ok, %{done: true} = r} -> [r]
      {:ok, r} -> [r | drain()]
    end
  end

  # Rules are created before the transactions so `create_rule/2`'s retroactive
  # apply has nothing to touch and the action does all the work.
  defp payee_rule(scope, payee, group_name) do
    group = group_fixture(scope, group_name)

    {:ok, _} =
      Transactions.create_rule(scope, %{
        "name" => payee,
        "group_id" => group.id,
        "expression" => "payee:" <> payee
      })

    group
  end

  describe "run/2" do
    test "drains all pending transactions one per call", %{scope: scope} do
      payee_rule(scope, "Stadtwerke", "Versorger")
      payee_rule(scope, "Supermarkt", "Lebensmittel")

      transaction_fixture(scope, %{payee: "Stadtwerke", purpose: "Stromrechnung"})
      transaction_fixture(scope, %{payee: "Supermarkt", purpose: "Einkauf"})

      results = drain()
      assert Enum.sum(Enum.map(results, & &1.classified)) == 2
      assert List.last(results).done == true

      labels = Transactions.list_transactions(scope) |> Enum.map(& &1.group.name) |> Enum.sort()
      assert labels == ["Lebensmittel", "Versorger"]
    end

    test "ignores transactions that already have a group", %{scope: scope} do
      group = group_fixture(scope, "Bestehend")
      transaction_fixture(scope, %{group_id: group.id, payee: "X"})
      transaction_fixture(scope, %{group_id: nil, payee: "Y"})

      assert {:ok, %{classified: 1, done: true}} = ClassifyPending.run(%{}, %{})
    end

    test "broadcasts {:transaction_updated, transaction} per classified row", %{scope: scope} do
      payee_rule(scope, "Stadtwerke", "Versorger")
      Transactions.subscribe(scope)

      transaction_fixture(scope, %{payee: "Stadtwerke", purpose: "Strom"})

      assert {:ok, %{classified: 1, done: true}} = ClassifyPending.run(%{}, %{})
      assert_receive {:transaction_updated, %{group: %{name: "Versorger"}}}
    end

    test "a row no rule matches goes to Sonstiges so the queue advances", %{scope: scope} do
      # Leaving it pending would block the queue: `list_pending(limit: 1)`
      # ordered by id ASC would pick the same row on every trigger.
      transaction_fixture(scope, %{payee: "X"})

      assert {:ok, %{classified: 1, done: true}} = ClassifyPending.run(%{}, %{})
      [t] = Transactions.list_transactions(scope)
      assert t.group.name == "Sonstiges"
    end

    test "is a no-op when there are no pending transactions" do
      assert {:ok, %{classified: 0, done: true}} = ClassifyPending.run(%{}, %{})
    end

    test "positive amounts without a matching rule go to Sonstiges", %{scope: scope} do
      transaction_fixture(scope, %{
        amount: "978.62",
        payee: "Hinrichs Lena",
        payer: "Renten Service",
        purpose: "RV-RENTE"
      })

      assert {:ok, %{classified: 1, done: true}} = ClassifyPending.run(%{}, %{})

      [t] = Transactions.list_transactions(scope)
      assert t.group.name == "Sonstiges"
    end
  end
end
