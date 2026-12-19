defmodule Finance.Banking.ConsentWorkerTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.BankingFixtures

  alias Finance.Banking.BankConnection
  alias Finance.Banking.ConsentWorker
  alias Finance.NotifierStub
  alias Finance.Repo

  setup do
    NotifierStub.subscribe()
    :ok
  end

  test "reminds once for a consent expiring within seven days", %{scope: scope} do
    expires = DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)

    connection =
      bank_connection_fixture(scope, %{status: "active", consent_valid_until: expires})

    assert :ok = perform_job(ConsentWorker, %{})
    assert_receive {:notification, text}
    assert text =~ "DKB"
    assert text =~ "läuft"

    assert Repo.get!(BankConnection, connection.id).last_consent_reminder_at

    assert :ok = perform_job(ConsentWorker, %{})
    refute_receive {:notification, _}, 50
  end

  test "does not remind outside the warning window", %{scope: scope} do
    expires = DateTime.add(DateTime.utc_now(), 30, :day) |> DateTime.truncate(:second)
    bank_connection_fixture(scope, %{status: "active", consent_valid_until: expires})

    assert :ok = perform_job(ConsentWorker, %{})
    refute_receive {:notification, _}, 50
  end

  test "does nothing when PSD2 is disabled", %{scope: scope} do
    previous = Application.get_env(:finance, :psd2_enabled)
    Application.put_env(:finance, :psd2_enabled, false)
    on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

    expires = DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)
    bank_connection_fixture(scope, %{status: "active", consent_valid_until: expires})

    assert :ok = perform_job(ConsentWorker, %{})
    refute_receive {:notification, _}, 50
  end

  test "skips FinTS connections", %{scope: scope} do
    expires = DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)

    bank_connection_fixture(scope, %{
      provider: "fints",
      status: "active",
      consent_valid_until: expires
    })

    assert :ok = perform_job(ConsentWorker, %{})
    refute_receive {:notification, _}, 50
  end

  test "uses expired wording for a passed consent", %{scope: scope} do
    expires = DateTime.add(DateTime.utc_now(), -3, :day) |> DateTime.truncate(:second)
    bank_connection_fixture(scope, %{status: "active", consent_valid_until: expires})

    assert :ok = perform_job(ConsentWorker, %{})
    assert_receive {:notification, text}
    assert text =~ "abgelaufen"
  end
end
