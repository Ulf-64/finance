defmodule Finance.Banking.SyncWorker do
  @moduledoc """
  Runs one bank connection sync in the background.

  `unique` with a 6-hour period means a manual "sync now" and the scheduled
  sync collapse into one job per connection. The sync itself is idempotent, so
  the period is a courtesy to the bank's rate limits, not a correctness
  requirement.
  """

  use Oban.Worker,
    queue: :banking,
    max_attempts: 5,
    unique: [period: 6 * 60 * 60, keys: [:connection_id]]

  alias Finance.Banking.Sync

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"connection_id" => connection_id}}) do
    case Sync.run(connection_id) do
      {:ok, _counts} -> :ok
      {:discard, reason} -> {:discard, reason}
      {:rate_limited, _reason} -> {:snooze, 15 * 60}
      {:error, reason} -> {:error, reason}
    end
  end
end
