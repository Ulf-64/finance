defmodule Finance.ContractsAgentTest do
  @moduledoc """
  End-to-end check that the Jido wiring actually works: a membership change
  enqueues the contract, the signal reaches `ContractAgent`, and the analysis
  lands in the database.

  Not `async` on purpose — the agent runs in its own process and needs the
  shared SQL sandbox to see the test's data.
  """
  use Finance.DataCase, async: false

  alias Finance.Contracts

  import Finance.TransactionsFixtures

  setup do
    # Async triggering is off in test config so other suites don't run the
    # agent outside the sandbox; this suite is exactly about that round-trip.
    Application.put_env(:finance, :auto_analyze_contracts, true)

    on_exit(fn ->
      Application.put_env(:finance, :auto_analyze_contracts, false)

      # Each analysis re-triggers the agent, so when the last assertion passes
      # one more signal is typically still in the mailbox. This `on_exit` is
      # registered after DataCase's, hence runs *before* it — so the trailing
      # run completes while the sandbox connection is still checked out
      # instead of logging an ownership error against a rolled-back user.
      Process.sleep(100)
    end)

    # The agent is started by Finance.Application; assert rather than skip, so
    # a broken supervisor doesn't make this suite silently vacuous.
    assert is_pid(Finance.Jido.whereis(Finance.Contracts.ContractAgent.id())),
           "ContractAgent is not running — check Finance.Application"

    :ok
  end

  test "assigning a booking makes the agent analyze the contract", %{scope: scope} do
    Contracts.subscribe(scope)

    first =
      transaction_fixture(scope, %{
        booking_date: ~D[2024-04-01],
        payee: "HUK-COBURG",
        amount: "-300.00"
      })

    second =
      transaction_fixture(scope, %{
        booking_date: ~D[2025-04-01],
        payee: "HUK-COBURG",
        amount: "-345.00"
      })

    {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Hausrat"})
    {:ok, contract} = Contracts.add_transaction(scope, contract, first.id)
    {:ok, contract} = Contracts.add_transaction(scope, contract, second.id)

    id = contract.id

    # Proves the broadcast path works at all — but not *which* analysis it
    # reports: both `add_transaction` calls clear `last_analyzed_at` and
    # trigger the agent, so this can be the run over the first booking alone.
    assert_receive {:contract_analyzed, ^id}, 5_000

    # Hence wait for the settled state before asserting on the numbers.
    # Keying on `occurrences` rather than on the broadcast count: a trailing
    # signal from an earlier test can trigger an extra run, same reason
    # `queue_all/1` below polls instead of counting messages.
    assert eventually(fn ->
             Contracts.get_contract!(scope, id).occurrences == 2 and
               Contracts.count_pending(scope) == 0
           end),
           "agent did not analyze the contract with both bookings"

    analyzed = Contracts.get_contract!(scope, id)
    assert analyzed.trend == "rising"
    assert analyzed.cadence == "annual"
    assert analyzed.latest_delta_pct == 15.0
    refute is_nil(analyzed.last_analyzed_at)
  end

  test "queue_all/1 makes the agent work through every contract", %{scope: scope} do
    Contracts.subscribe(scope)

    for name <- ["Hausrat", "KFZ", "Rechtsschutz"] do
      {:ok, _} = Contracts.create_contract(scope, %{"name" => name})
    end

    assert Contracts.queue_all(scope) == 3

    # Waiting on "the queue drained" rather than on exactly three broadcasts:
    # the agent re-triggers itself, and a trailing signal from an earlier test
    # can analyze one of these contracts too, which made the message count
    # occasionally off by one under full-suite load.
    assert eventually(fn -> Contracts.count_pending(scope) == 0 end),
           "agent did not work through the queue"
  end

  # Polls `fun` until it returns true or the budget runs out.
  defp eventually(fun, remaining_ms \\ 5_000) do
    cond do
      fun.() -> true
      remaining_ms <= 0 -> false
      true -> Process.sleep(50) && eventually(fun, remaining_ms - 50)
    end
  end
end
