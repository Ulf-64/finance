defmodule Finance.NotificationsAgentTest do
  @moduledoc """
  End-to-end check of the Jido wiring: the signal reaches `NotificationAgent`
  and the checks actually run against the database.

  Asserts on the dedup ledger rather than on the message text — `NotifierStub`
  routes via the process dictionary, so a message raised inside the agent
  process never reaches this one.

  Not `async` on purpose: the agent runs in its own process and needs the
  shared SQL sandbox to see the test's data.
  """
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Notifications
  alias Finance.Transactions

  setup do
    # Async triggering is off in test config so other suites don't run the
    # agent outside the sandbox; this suite is exactly about that round-trip.
    Application.put_env(:finance, :auto_notify, true)

    on_exit(fn ->
      Application.put_env(:finance, :auto_notify, false)
      # Let a trailing signal finish while the sandbox connection is still
      # checked out, instead of logging an ownership error afterwards.
      Process.sleep(100)
    end)

    assert is_pid(Finance.Jido.whereis(Finance.Notifications.NotificationAgent.id())),
           "NotificationAgent is not running — check Finance.Application"

    :ok
  end

  test "run_checks_async/1 makes the agent deliver a pending alert", %{scope: scope} do
    {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
    {:ok, group} = Transactions.update_group(group, %{budget_amount: "100"})

    transaction_fixture(scope, %{
      booking_date: Date.utc_today(),
      amount: "-250.00",
      payee: "Rewe",
      group_id: group.id
    })

    assert Notifications.run_checks_async(scope.user.id) == :ok

    assert eventually(fn -> Notifications.sent_count(scope) >= 1 end),
           "agent did not run the notification checks"
  end

  test "a signal for a deleted user is a no-op" do
    assert Notifications.run_checks_async(-1) == :ok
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
