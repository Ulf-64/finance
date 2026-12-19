defmodule Finance.Statements.ScheduleWorker do
  @moduledoc """
  Daily fan-out for automatic statement retrieval (SPECIFICATION.md §8.6.1.3).

  `statement_settings.next_run_on` already handles the two timing rules: a
  missed day is caught up on the next start, and an empty month retries daily
  until a new statement exists.
  """

  use Oban.Worker, queue: :banking, max_attempts: 3

  alias Finance.Statements
  alias Finance.Statements.FetchWorker

  @impl Oban.Worker
  def perform(_job) do
    Statements.due_settings()
    |> Enum.each(fn setting ->
      %{account_id: setting.account_id}
      |> FetchWorker.new()
      |> Oban.insert()
    end)

    :ok
  end
end
