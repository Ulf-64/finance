defmodule Finance.Statements.FetchWorker do
  @moduledoc """
  Retrieves statements for one account (SPECIFICATION.md §8.6.1.2).

  Automatic runs are started by `Finance.Statements.ScheduleWorker`. They use
  the cached FinTS PIN only: if the bank asks for a TAN, the run is recorded
  as an error and repeated by the daily schedule instead of blocking a queue.
  """

  use Oban.Worker, queue: :banking, max_attempts: 1

  require Logger

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Accounts.User
  alias Finance.Repo
  alias Finance.Statements

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id}}) do
    with %Account{} = account <- Repo.get(Account, account_id),
         %User{} = user <- Repo.get(User, account.user_id) do
      case Statements.fetch(Scope.for_user(user), account, mode: :auto) do
        {:ok, summary} ->
          Logger.info("statement fetch for account #{account_id}: #{inspect(summary)}")
          :ok

        {:error, reason} ->
          Logger.warning(
            "statement fetch for account #{account_id} failed: #{Statements.error_message(reason)}"
          )

          :ok
      end
    else
      nil -> :ok
    end
  end
end
