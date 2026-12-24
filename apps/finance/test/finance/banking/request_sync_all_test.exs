defmodule Finance.Banking.RequestSyncAllTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.AccountsFixtures
  import Finance.BankingFixtures

  alias Finance.Banking
  alias Finance.Banking.SyncWorker

  test "enqueues a sync for the user's active PSD2 connections only", %{scope: scope} do
    active = bank_connection_fixture(scope, %{provider: "stub", status: "active"})
    fints = bank_connection_fixture(scope, %{provider: "fints", status: "active"})
    revoked = bank_connection_fixture(scope, %{provider: "stub", status: "revoked"})

    other = bank_connection_fixture(user_scope_fixture(), %{provider: "stub", status: "active"})

    assert Banking.request_sync_all(scope) == 1

    assert_enqueued(worker: SyncWorker, args: %{connection_id: active.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: fints.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: revoked.id})
    refute_enqueued(worker: SyncWorker, args: %{connection_id: other.id})
  end

  test "enqueues nothing when PSD2 is disabled", %{scope: scope} do
    previous = Application.get_env(:finance, :psd2_enabled)
    Application.put_env(:finance, :psd2_enabled, false)
    on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

    connection = bank_connection_fixture(scope, %{provider: "stub", status: "active"})

    assert Banking.request_sync_all(scope) == 0
    refute_enqueued(worker: SyncWorker, args: %{connection_id: connection.id})
  end
end
