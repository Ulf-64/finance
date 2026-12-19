defmodule Finance.SavingsTest do
  use Finance.DataCase, async: false

  alias Finance.Savings
  alias Finance.SavingsGoal

  describe "create_goal/1" do
    test "creates a goal with required fields", %{scope: scope} do
      assert {:ok, %SavingsGoal{} = goal} =
               Savings.create_goal(scope, %{name: "Notgroschen", target_amount: "5000.00"})

      assert goal.name == "Notgroschen"
      assert Decimal.equal?(goal.target_amount, Decimal.new("5000.00"))
      assert Decimal.equal?(goal.current_amount, Decimal.new("0"))
    end

    test "accepts current_amount, target_date, and description", %{scope: scope} do
      assert {:ok, goal} =
               Savings.create_goal(scope, %{
                 name: "Urlaub",
                 target_amount: "1500.00",
                 current_amount: "300.00",
                 target_date: ~D[2026-08-01],
                 description: "Italien, August"
               })

      assert Decimal.equal?(goal.current_amount, Decimal.new("300.00"))
      assert goal.target_date == ~D[2026-08-01]
      assert goal.description == "Italien, August"
    end

    test "rejects missing name", %{scope: scope} do
      assert {:error, changeset} = Savings.create_goal(scope, %{target_amount: "100"})
      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects missing target_amount", %{scope: scope} do
      assert {:error, changeset} = Savings.create_goal(scope, %{name: "X"})
      assert %{target_amount: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects non-positive target_amount", %{scope: scope} do
      assert {:error, changeset} = Savings.create_goal(scope, %{name: "X", target_amount: "0"})
      assert %{target_amount: [_]} = errors_on(changeset)

      assert {:error, changeset} = Savings.create_goal(scope, %{name: "X", target_amount: "-10"})
      assert %{target_amount: [_]} = errors_on(changeset)
    end

    test "rejects negative current_amount", %{scope: scope} do
      assert {:error, changeset} =
               Savings.create_goal(scope, %{name: "X", target_amount: "100", current_amount: "-1"})

      assert %{current_amount: [_]} = errors_on(changeset)
    end

    test "rejects duplicate names", %{scope: scope} do
      {:ok, _} = Savings.create_goal(scope, %{name: "Notgroschen", target_amount: "5000"})

      assert {:error, changeset} =
               Savings.create_goal(scope, %{name: "Notgroschen", target_amount: "100"})

      assert %{name: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "list_goals/0" do
    test "returns goals sorted by name", %{scope: scope} do
      {:ok, _} = Savings.create_goal(scope, %{name: "Zeta", target_amount: "100"})
      {:ok, _} = Savings.create_goal(scope, %{name: "Alpha", target_amount: "100"})
      {:ok, _} = Savings.create_goal(scope, %{name: "Mitte", target_amount: "100"})

      names = Savings.list_goals(scope) |> Enum.map(& &1.name)
      assert names == ["Alpha", "Mitte", "Zeta"]
    end
  end

  describe "update_goal/2" do
    test "updates current_amount", %{scope: scope} do
      {:ok, goal} = Savings.create_goal(scope, %{name: "X", target_amount: "1000"})
      assert {:ok, updated} = Savings.update_goal(goal, %{current_amount: "250.50"})
      assert Decimal.equal?(updated.current_amount, Decimal.new("250.50"))
    end
  end

  describe "delete_goal/1" do
    test "removes the goal", %{scope: scope} do
      {:ok, goal} = Savings.create_goal(scope, %{name: "X", target_amount: "100"})
      assert {:ok, _} = Savings.delete_goal(goal)
      assert_raise Ecto.NoResultsError, fn -> Savings.get_goal!(scope, goal.id) end
    end
  end

  describe "SavingsGoal.progress_pct/1" do
    test "computes 0% for new goal with no progress" do
      goal = %SavingsGoal{target_amount: Decimal.new("1000"), current_amount: Decimal.new("0")}
      assert SavingsGoal.progress_pct(goal) == 0.0
    end

    test "computes percent based on current vs target" do
      goal = %SavingsGoal{target_amount: Decimal.new("1000"), current_amount: Decimal.new("250")}
      assert SavingsGoal.progress_pct(goal) == 25.0
    end

    test "uncapped — exceeding the target yields > 100%" do
      goal = %SavingsGoal{target_amount: Decimal.new("100"), current_amount: Decimal.new("150")}
      assert SavingsGoal.progress_pct(goal) == 150.0
    end

    test "guards against division by zero when target = 0" do
      goal = %SavingsGoal{target_amount: Decimal.new("0"), current_amount: Decimal.new("10")}
      assert SavingsGoal.progress_pct(goal) == 0.0
    end
  end
end
