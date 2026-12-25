defmodule Finance.Banking.StrikeSyncWorker do
  @moduledoc """
  Periodic refresh of the Strike balances (`Finance.Banking.strike_sync/1`).

  The Strike API key is server-wide, so the first sync is started by hand
  from the accounts page; it creates the `"strike"` connection. This worker
  refreshes every active Strike connection afterwards, skipping users who
  turned automatic refreshes off. Does nothing without an API key.
  """

  use Oban.Worker, queue: :banking, max_attempts: 3

  import Ecto.Query

  require Logger

  alias Finance.Accounts.Scope
  alias Finance.Accounts.User
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Repo
  alias Finance.UserSetting

  @impl Oban.Worker
  def perform(_job) do
    if Banking.strike_configured?(), do: sync_all(), else: :ok
  end

  defp sync_all do
    BankConnection
    |> join(:inner, [c], u in User, on: u.id == c.user_id)
    |> join(:left, [c, u], s in UserSetting, on: s.user_id == c.user_id)
    |> where([c, u, s], c.status == "active" and c.provider == "strike")
    # A missing row means the user never changed the default (on).
    |> where([c, u, s], is_nil(s.id) or s.auto_refresh_accounts == true)
    |> select([c, u], u)
    |> Repo.all()
    |> Enum.each(fn user ->
      case Banking.strike_sync(Scope.for_user(user)) do
        {:ok, _summary} -> :ok
        {:error, reason} -> Logger.warning("Strike sync failed: #{inspect(reason)}")
      end
    end)

    :ok
  end
end
