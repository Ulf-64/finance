defmodule Finance.Banking.ScheduleSyncsWorkerTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.BankingFixtures

  alias Finance.Banking.ScheduleSyncsWorker
  alias Finance.Banking.SyncWorker
  alias Finance.Settings

  test "enqueues a sync for active PSD2 connections only", %{scope: scope} do
    active = bank_connection_fixture(scope, %{provider: "stub", status: "active"})
    fints = bank_connection_fixture(scope, %{provider: "fints", status: "active"})
    comdirect = bank_connection_fixture(scope, %{provider: "comdirect_rest", status: "active"})

    trade_republic =
      bank_connection_fixture(scope, %{provider: "trade_republic", status: "active"})

    hanseatic = bank_connection_fixture(scope, %{provider: "hanseatic", status: "active"})
    revoked = bank_connection_fixture(scope, %{provider: "stub", status: "revoked"})

    assert :ok = perform_job(ScheduleSyncsWorker, %{})

    assert_enqueued(worker: SyncWorker, args: %{connection_id: active.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: fints.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: comdirect.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: trade_republic.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: hanseatic.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: revoked.id})
  end

  test "does nothing when PSD2 is disabled", %{scope: scope} do
    previous = Application.get_env(:finance, :psd2_enabled)
    Application.put_env(:finance, :psd2_enabled, false)
    on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

    connection = bank_connection_fixture(scope, %{provider: "stub", status: "active"})

    assert :ok = perform_job(ScheduleSyncsWorker, %{})

    refute_enqueued(worker: SyncWorker, args: %{connection_id: connection.id})
  end

  test "skips connections whose user turned automatic refreshes off", %{scope: scope} do
    {:ok, _} =
      Settings.update_settings(scope, %{"auto_refresh_accounts" => "false"})

    connection = bank_connection_fixture(scope, %{provider: "stub", status: "active"})

    assert :ok = perform_job(ScheduleSyncsWorker, %{})

    refute_enqueued(worker: SyncWorker, args: %{connection_id: connection.id})
  end
end
