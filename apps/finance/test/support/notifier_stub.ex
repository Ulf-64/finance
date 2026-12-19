defmodule Finance.NotifierStub do
  @moduledoc """
  Notifier for tests — no network, no bot token.

  Forwards each message to a subscribed test process as
  `{:notification, text}`, so tests assert on what would have been sent:

      Finance.NotifierStub.subscribe()
      ...
      assert_receive {:notification, text}

  Without a subscriber the message is dropped, which keeps suites that don't
  care about notifications quiet.

  The subscriber lives in the process dictionary, so this only observes
  notifications raised in the *same* process — fine for tests driving
  `Contracts.analyze/2` directly, and it keeps concurrent async tests from
  seeing each other's messages.
  """

  @behaviour Finance.Notifier

  @key {__MODULE__, :subscriber}

  @doc "Routes subsequent notifications to the calling process."
  def subscribe do
    Process.put(@key, self())
    :ok
  end

  @impl Finance.Notifier
  def send_message(text) when is_binary(text) do
    case Process.get(@key) do
      pid when is_pid(pid) -> send(pid, {:notification, text})
      _ -> :ok
    end

    :ok
  end
end
