defmodule Finance.Transactions.Actions.ClassifyPending do
  @moduledoc """
  Picks the next transaction with `group_id IS NULL`, classifies it via
  `Finance.Transactions.reclassify/1`, and re-triggers itself while more
  pending transactions remain.

  Single-row execution keeps each action invocation short so the Jido
  default timeout doesn't fire.
  """

  use Jido.Action,
    name: "classify_pending",
    description: "Classify the next pending transaction and re-trigger if more remain.",
    schema: []

  alias Finance.Notifications
  alias Finance.Transactions

  @impl true
  def run(_params, _context) do
    case Transactions.list_pending(limit: 1) do
      [] ->
        {:ok, %{classified: 0, done: true}}

      [transaction] ->
        case Transactions.reclassify(transaction) do
          :ok ->
            remaining = Transactions.count_pending()

            if remaining > 0 do
              Transactions.classify_pending_async()
            else
              # Queue drained: categories are settled, so the budget and
              # anomaly checks now see the freshly imported bookings.
              Notifications.run_checks_async(transaction.user_id)
            end

            {:ok, %{classified: 1, done: remaining == 0}}

          :skip ->
            # Don't re-trigger: would loop forever on a transaction we can't
            # classify. A future import call will trigger the agent again.
            {:ok, %{classified: 0, done: true}}
        end
    end
  end
end
