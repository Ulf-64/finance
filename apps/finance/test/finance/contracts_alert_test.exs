defmodule Finance.ContractsAlertTest do
  @moduledoc """
  Price alerts: when a contract's newest booking moved the price, the user gets
  exactly one message — and re-analysis stays quiet.
  """
  # Not async: the delivery-failure test swaps the globally configured notifier.
  use Finance.DataCase, async: false

  alias Finance.Contracts
  alias Finance.Contracts.PriceAlert
  alias Finance.Contracts.PriceHistory
  alias Finance.NotifierStub

  import Finance.TransactionsFixtures

  setup do
    NotifierStub.subscribe()
    :ok
  end

  defp premium(scope, date, amount) do
    transaction_fixture(scope, %{
      booking_date: date,
      payee: "Allianz Versicherung",
      amount: amount,
      purpose: "Beitrag #{date}"
    })
  end

  defp contract_with(scope, transactions, name \\ "KFZ-Versicherung") do
    {:ok, contract} = Contracts.create_contract(scope, %{"name" => name})

    Enum.reduce(transactions, contract, fn tx, acc ->
      {:ok, updated} = Contracts.add_transaction(scope, acc, tx.id)
      updated
    end)
  end

  describe "alerting" do
    test "notifies when the premium rose", %{scope: scope} do
      contract =
        contract_with(scope, [
          premium(scope, ~D[2024-03-01], "-420.00"),
          premium(scope, ~D[2025-03-01], "-455.00")
        ])

      {:ok, analyzed} = Contracts.analyze(scope, contract)

      assert_receive {:notification, text}
      assert text =~ "teurer geworden"
      assert text =~ "KFZ-Versicherung"
      assert text =~ "-420,00 €"
      assert text =~ "-455,00 €"
      assert text =~ "+35,00 €"
      assert text =~ "+8,3 %"
      assert text =~ "jährlich"

      # The alert is now tied to the newest booking.
      assert analyzed.notified_transaction_id == List.last(contract.transactions).id
    end

    test "notifies when the premium fell", %{scope: scope} do
      contract =
        contract_with(scope, [
          premium(scope, ~D[2024-03-01], "-500.00"),
          premium(scope, ~D[2025-03-01], "-400.00")
        ])

      {:ok, _} = Contracts.analyze(scope, contract)

      assert_receive {:notification, text}
      assert text =~ "günstiger geworden"
      assert text =~ "-20,0 %"
    end

    test "stays quiet when the price is stable", %{scope: scope} do
      contract =
        contract_with(scope, [
          premium(scope, ~D[2024-03-01], "-100.00"),
          premium(scope, ~D[2025-03-01], "-101.00")
        ])

      {:ok, analyzed} = Contracts.analyze(scope, contract)

      refute_receive {:notification, _}
      assert is_nil(analyzed.notified_transaction_id)
    end

    test "stays quiet with a single booking", %{scope: scope} do
      contract = contract_with(scope, [premium(scope, ~D[2025-03-01], "-420.00")])

      {:ok, _} = Contracts.analyze(scope, contract)

      refute_receive {:notification, _}
    end

    test "re-analysis does not notify again", %{scope: scope} do
      contract =
        contract_with(scope, [
          premium(scope, ~D[2024-03-01], "-420.00"),
          premium(scope, ~D[2025-03-01], "-455.00")
        ])

      {:ok, analyzed} = Contracts.analyze(scope, contract)
      assert_receive {:notification, _}

      # "Alle neu prüfen" re-queues everything; the newest booking is unchanged.
      Contracts.queue_all(scope)
      {:ok, _} = Contracts.analyze(scope, Contracts.get_contract!(scope, analyzed.id))

      refute_receive {:notification, _}
    end

    test "a newer booking triggers a fresh alert", %{scope: scope} do
      contract =
        contract_with(scope, [
          premium(scope, ~D[2023-03-01], "-420.00"),
          premium(scope, ~D[2024-03-01], "-455.00")
        ])

      {:ok, _} = Contracts.analyze(scope, contract)
      assert_receive {:notification, _}

      newer = premium(scope, ~D[2025-03-01], "-512.00")
      {:ok, contract} = Contracts.add_transaction(scope, contract, newer.id)
      {:ok, analyzed} = Contracts.analyze(scope, contract)

      assert_receive {:notification, text}
      assert text =~ "+57,00 €"
      assert text =~ "+12,5 %"
      # Three bookings, so the whole-term change is worth its own line.
      assert text =~ "Seit Beginn"
      assert text =~ "+21,9 %"

      assert analyzed.notified_transaction_id == newer.id
    end

    test "delivery failure does not break the analysis", %{scope: scope} do
      # A notifier that blows up stands in for Telegram being unreachable.
      Application.put_env(:finance, :notifier, Finance.ContractsAlertTest.ExplodingNotifier)
      on_exit(fn -> Application.put_env(:finance, :notifier, NotifierStub) end)

      contract =
        contract_with(scope, [
          premium(scope, ~D[2024-03-01], "-420.00"),
          premium(scope, ~D[2025-03-01], "-455.00")
        ])

      assert {:ok, analyzed} = Contracts.analyze(scope, contract)
      assert analyzed.trend == "rising"
      refute is_nil(analyzed.last_analyzed_at)
    end
  end

  describe "PriceAlert.message/2" do
    test "omits the whole-term line when it repeats the step change", %{scope: scope} do
      history =
        PriceHistory.analyze([
          premium(scope, ~D[2024-03-01], "-420.00"),
          premium(scope, ~D[2025-03-01], "-455.00")
        ])

      text = PriceAlert.message(%{name: "KFZ"}, history)

      assert text =~ "+8,3 %"
      refute text =~ "Seit Beginn"
    end

    test "escapes HTML in the contract name", %{scope: scope} do
      history =
        PriceHistory.analyze([
          premium(scope, ~D[2024-03-01], "-420.00"),
          premium(scope, ~D[2025-03-01], "-455.00")
        ])

      text = PriceAlert.message(%{name: "Haus & <Hof>"}, history)

      assert text =~ "Haus &amp; &lt;Hof&gt;"
      refute text =~ "<Hof>"
    end

    test "formats thousands in German notation", %{scope: scope} do
      history =
        PriceHistory.analyze([
          premium(scope, ~D[2024-03-01], "-1200.00"),
          premium(scope, ~D[2025-03-01], "-1450.50")
        ])

      text = PriceAlert.message(%{name: "Gebäudeversicherung"}, history)

      assert text =~ "-1.200,00 €"
      assert text =~ "-1.450,50 €"
    end
  end

  defmodule ExplodingNotifier do
    @moduledoc false
    @behaviour Finance.Notifier

    @impl true
    def send_message(_text), do: raise("telegram down")
  end
end
