defmodule Finance.Banking.ScheduleSyncsWorker do
  @moduledoc """
  Periodic fan-out: enqueues one `SyncWorker` per active connection of the
  configured PSD2 provider (Enable Banking). Connections of users who turned
  automatic refreshes off in the settings are skipped.

  Does nothing while PSD2 is disabled (`Finance.Banking.psd2_enabled?/0`).

  FinTS connections are refreshed through the native client, and the direct
  web-login providers (Comdirect, Trade Republic, Hanseatic Bank) have their
  own interactive sync flows — none of them may run through the PSD2 API.
  """

  use Oban.Worker, queue: :banking, max_attempts: 3

  import Ecto.Query

  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Banking.Source
  alias Finance.Banking.SyncWorker
  alias Finance.Repo
  alias Finance.UserSetting

  @impl Oban.Worker
  def perform(_job) do
    if Banking.psd2_enabled?(), do: enqueue_syncs(), else: :ok
  end

  defp enqueue_syncs do
    provider = Source.impl().provider()

    BankConnection
    |> join(:left, [c], s in UserSetting, on: s.user_id == c.user_id)
    |> where([c, s], c.status == "active" and c.provider == ^provider)
    # A missing row means the user never changed the default (on).
    |> where([c, s], is_nil(s.id) or s.auto_refresh_accounts == true)
    |> select([c], c.id)
    |> Repo.all()
    |> Enum.each(fn connection_id ->
      %{connection_id: connection_id}
      |> SyncWorker.new()
      |> Oban.insert()
    end)

    :ok
  end
end
