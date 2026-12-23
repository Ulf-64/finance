defmodule Finance.ContractsTest do
  use Finance.DataCase, async: false

  alias Finance.Contracts
  alias Finance.Contracts.Actions.AnalyzeContracts
  alias Finance.Contracts.PriceHistory

  import Finance.TransactionsFixtures

  # A policy whose payee text changes every year — the case automatic
  # counterparty grouping cannot handle.
  defp insurance_series(scope) do
    [
      transaction_fixture(scope, %{
        booking_date: ~D[2023-03-01],
        payee: "Allianz Vers.-AG RG 4711",
        amount: "-420.00",
        purpose: "Beitrag KFZ 2023"
      }),
      transaction_fixture(scope, %{
        booking_date: ~D[2024-03-01],
        payee: "ALLIANZ VERSICHERUNGS-AG 0815",
        amount: "-455.00",
        purpose: "Beitrag KFZ 2024"
      }),
      transaction_fixture(scope, %{
        booking_date: ~D[2025-03-03],
        payee: "Allianz Versicherung AG",
        amount: "-512.00",
        purpose: "Beitrag KFZ 2025"
      })
    ]
  end

  defp contract_with(scope, transactions, name \\ "KFZ-Versicherung") do
    {:ok, contract} = Contracts.create_contract(scope, %{"name" => name})

    contract =
      Enum.reduce(transactions, contract, fn tx, acc ->
        {:ok, updated} = Contracts.add_transaction(scope, acc, tx.id)
        updated
      end)

    contract
  end

  describe "create_contract/2" do
    test "requires a name", %{scope: scope} do
      assert {:error, changeset} = Contracts.create_contract(scope, %{"name" => ""})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "rejects a duplicate name for the same user", %{scope: scope} do
      assert {:ok, _} = Contracts.create_contract(scope, %{"name" => "Hausrat"})
      assert {:error, changeset} = Contracts.create_contract(scope, %{"name" => "Hausrat"})
      assert "ein Vertrag mit diesem Namen existiert bereits" in errors_on(changeset).name
    end

    test "starts out queued for analysis", %{scope: scope} do
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Hausrat"})
      assert is_nil(contract.last_analyzed_at)
      assert Contracts.count_pending(scope) == 1
    end
  end

  describe "add_transaction/3" do
    test "adopts the counterparty of the first booking only", %{scope: scope} do
      [first, second | _] = insurance_series(scope)
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "KFZ"})

      {:ok, contract} = Contracts.add_transaction(scope, contract, first.id)
      assert contract.counterparty == "Allianz Vers.-AG RG 4711"

      # The second booking's payee differs; adopting it would break suggestions.
      {:ok, contract} = Contracts.add_transaction(scope, contract, second.id)
      assert contract.counterparty == "Allianz Vers.-AG RG 4711"
      assert length(contract.transactions) == 2
    end

    test "is idempotent", %{scope: scope} do
      [tx | _] = insurance_series(scope)
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "KFZ"})

      {:ok, contract} = Contracts.add_transaction(scope, contract, tx.id)
      {:ok, contract} = Contracts.add_transaction(scope, contract, tx.id)

      assert length(contract.transactions) == 1
    end

    test "refuses a booking of another user", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      foreign = transaction_fixture(other)
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "KFZ"})

      assert {:error, :not_found} = Contracts.add_transaction(scope, contract, foreign.id)
    end

    test "re-queues the contract for analysis", %{scope: scope} do
      [tx | _] = insurance_series(scope)
      contract = contract_with(scope, [tx])
      {:ok, contract} = Contracts.analyze(scope, contract)
      refute is_nil(contract.last_analyzed_at)

      {:ok, contract} = Contracts.add_transaction(scope, contract, tx.id)
      assert is_nil(contract.last_analyzed_at)
    end
  end

  describe "remove_transaction/3" do
    test "drops the membership but keeps the booking", %{scope: scope} do
      [first, second | _] = insurance_series(scope)
      contract = contract_with(scope, [first, second])

      {:ok, contract} = Contracts.remove_transaction(scope, contract, second.id)

      assert Enum.map(contract.transactions, & &1.id) == [first.id]
      assert Finance.Transactions.get_transaction!(scope, second.id)
    end
  end

  describe "suggestions/2" do
    test "offers unassigned bookings with the same derived counterparty", %{scope: scope} do
      same_a =
        transaction_fixture(scope, %{
          booking_date: ~D[2024-01-05],
          payee: "HUK-COBURG",
          amount: "-90.00"
        })

      same_b =
        transaction_fixture(scope, %{
          booking_date: ~D[2025-01-05],
          payee: "HUK-COBURG",
          amount: "-95.00"
        })

      _unrelated = transaction_fixture(scope, %{payee: "REWE", amount: "-20.00"})

      contract = contract_with(scope, [same_a], "Hausrat")

      assert Enum.map(Contracts.suggestions(scope, contract), & &1.id) == [same_b.id]
    end

    test "is empty without a counterparty", %{scope: scope} do
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Leer"})
      assert Contracts.suggestions(scope, contract) == []
    end
  end

  describe "add_suggestions/2" do
    test "assigns every suggestion at once", %{scope: scope} do
      for year <- [2023, 2024, 2025] do
        transaction_fixture(scope, %{
          booking_date: Date.new!(year, 6, 1),
          payee: "HUK-COBURG",
          amount: "-90.00"
        })
      end

      [first | _] = Finance.Transactions.list_transactions(scope)
      contract = contract_with(scope, [first], "Hausrat")

      assert {:ok, contract, 2} = Contracts.add_suggestions(scope, contract)
      assert length(contract.transactions) == 3
    end
  end

  describe "PriceHistory.analyze/1" do
    test "reports a rising premium step by step", %{scope: scope} do
      series = insurance_series(scope)
      history = PriceHistory.analyze(series)

      assert history.occurrences == 3
      assert history.cadence == :annual
      assert history.trend == :rising

      # 420 -> 455 -> 512, compared consecutively on absolute amounts.
      assert [first, second, third] = history.steps
      assert first.delta == nil
      assert Decimal.equal?(second.delta, Decimal.new("35.00"))
      assert second.delta_pct == 8.3
      assert Decimal.equal?(third.delta, Decimal.new("57.00"))
      assert third.delta_pct == 12.5

      assert history.latest_delta_pct == 12.5
      # 420 -> 512 over the whole term.
      assert history.total_delta_pct == 21.9
    end

    test "flags a falling premium", %{scope: scope} do
      series = [
        transaction_fixture(scope, %{booking_date: ~D[2024-03-01], amount: "-500.00"}),
        transaction_fixture(scope, %{booking_date: ~D[2025-03-01], amount: "-400.00"})
      ]

      history = PriceHistory.analyze(series)
      assert history.trend == :falling
      assert history.latest_delta_pct == -20.0
    end

    test "treats sub-threshold movement as stable", %{scope: scope} do
      series = [
        transaction_fixture(scope, %{booking_date: ~D[2024-03-01], amount: "-100.00"}),
        transaction_fixture(scope, %{booking_date: ~D[2025-03-01], amount: "-101.00"})
      ]

      assert PriceHistory.analyze(series).trend == :stable
    end

    test "a single booking yields no verdict", %{scope: scope} do
      history = PriceHistory.analyze([transaction_fixture(scope)])

      assert history.occurrences == 1
      assert history.trend == :unknown
      assert history.latest_delta_pct == nil
      assert history.total_delta_pct == nil
    end

    test "an empty contract is handled", %{} do
      history = PriceHistory.analyze([])

      assert history.occurrences == 0
      assert history.steps == []
      assert history.trend == :unknown
      assert history.latest_amount == nil
    end

    test "ignores input order", %{scope: scope} do
      series = insurance_series(scope)

      assert PriceHistory.analyze(Enum.reverse(series)) == PriceHistory.analyze(series)
    end
  end

  describe "analyze/2" do
    test "persists the summary and clears the queue", %{scope: scope} do
      contract = contract_with(scope, insurance_series(scope))

      assert {:ok, analyzed} = Contracts.analyze(scope, contract)

      assert analyzed.trend == "rising"
      assert analyzed.cadence == "annual"
      assert analyzed.occurrences == 3
      assert Decimal.equal?(analyzed.latest_amount, Decimal.new("-512.00"))
      assert Decimal.equal?(analyzed.previous_amount, Decimal.new("-455.00"))
      assert analyzed.latest_delta_pct == 12.5
      refute is_nil(analyzed.last_analyzed_at)
      assert Contracts.count_pending(scope) == 0
    end

    # The agent loads a queued contract with its bookings and analyzes it a
    # moment later; a booking assigned in between must still be counted, or
    # the contract ends up analyzed without it.
    test "analyzes the current bookings, not the ones loaded earlier", %{scope: scope} do
      [first, second, third] = insurance_series(scope)
      contract = contract_with(scope, [first, second])
      {:ok, _} = Contracts.add_transaction(scope, contract, third.id)

      assert {:ok, analyzed} = Contracts.analyze(scope, contract)
      assert analyzed.occurrences == 3
    end
  end

  describe "AnalyzeContracts action" do
    test "works off one contract per run and reports when done", %{scope: scope} do
      contract_with(scope, insurance_series(scope), "KFZ")
      {:ok, _} = Contracts.create_contract(scope, %{"name" => "Hausrat"})

      assert Contracts.count_pending(scope) == 2

      assert {:ok, %{analyzed: 1, done: false}} =
               AnalyzeContracts.run(%{user_id: scope.user.id}, %{})

      assert {:ok, %{analyzed: 1, done: true}} =
               AnalyzeContracts.run(%{user_id: scope.user.id}, %{})

      assert {:ok, %{analyzed: 0, done: true}} =
               AnalyzeContracts.run(%{user_id: scope.user.id}, %{})

      assert Contracts.count_pending(scope) == 0
      assert Enum.map(Contracts.list_contracts(scope), & &1.trend) == ["unknown", "rising"]
    end
  end

  describe "queue_all/1" do
    test "re-enqueues every contract", %{scope: scope} do
      contract = contract_with(scope, insurance_series(scope))
      {:ok, _} = Contracts.analyze(scope, contract)
      assert Contracts.count_pending(scope) == 0

      assert Contracts.queue_all(scope) == 1
      assert Contracts.count_pending(scope) == 1
    end
  end

  describe "user isolation" do
    test "list_contracts only returns the user's own", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      {:ok, _} = Contracts.create_contract(scope, %{"name" => "Meiner"})
      {:ok, _} = Contracts.create_contract(other, %{"name" => "Fremder"})

      assert Enum.map(Contracts.list_contracts(scope), & &1.name) == ["Meiner"]
      assert Enum.map(Contracts.list_contracts(other), & &1.name) == ["Fremder"]
    end

    test "get_contract! refuses another user's contract", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      {:ok, foreign} = Contracts.create_contract(other, %{"name" => "Fremder"})

      assert_raise Ecto.NoResultsError, fn -> Contracts.get_contract!(scope, foreign.id) end
    end
  end
end
