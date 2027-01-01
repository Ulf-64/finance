defmodule FinanceWeb.AccountBankingTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  alias Finance.Accounts
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Banking.LedgerImport
  alias Finance.Banking.PinCache
  alias Finance.Banking.SyncWorker
  alias Finance.Repo

  setup :register_and_log_in_user

  defp connect!(scope) do
    connection =
      bank_connection_fixture(scope, %{
        provider: "stub",
        aspsp_name: "DKB",
        status: "active"
      })

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    account
    |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
    |> Repo.update!()

    connection
  end

  test "shows an empty state and links to the account setup", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/accounts")

    assert html =~ "Noch keine Bank verbunden"
    assert has_element?(view, "#open-connect-wizard")

    assert {:error, {:live_redirect, %{to: "/accounts/connect"}}} =
             view |> element("#open-connect-wizard") |> render_click()
  end

  test "offers the PIN prompt to password managers", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts")

    send(
      view.pid,
      {:tan_challenge, self(), %{"type" => "password", "username" => "kunde42"}}
    )

    assert has_element?(view, ~s(#tan-username[autocomplete="username"][value="kunde42"]))
    assert has_element?(view, ~s(label[for="tan-username"]), "Anmeldename")
    refute has_element?(view, "#tan-username.sr-only")
    assert has_element?(view, ~s(#tan-secret[autocomplete="current-password"]))

    send(view.pid, {:tan_challenge, self(), %{"type" => "tan", "text" => "TAN eingeben"}})

    refute has_element?(view, "#tan-username")
    assert has_element?(view, ~s(#tan-secret[autocomplete="one-time-code"]))
  end

  test "shows the connection status and queues a sync", %{conn: conn, scope: scope} do
    connection = connect!(scope)
    before = all_enqueued(worker: SyncWorker) |> length()

    {:ok, view, html} = live(conn, ~p"/accounts")

    assert html =~ "DKB"
    assert html =~ "Verbunden"
    assert has_element?(view, "#bank-connection-#{connection.id}")

    view |> element("#sync-now-#{connection.id}") |> render_click()

    assert all_enqueued(worker: SyncWorker) |> length() == before + 1
  end

  test "spins the sync icon while the connection syncs", %{conn: conn, scope: scope} do
    connection = connect!(scope)
    icon = "#sync-now-#{connection.id} [class*='animate-spin']"

    {:ok, view, _html} = live(conn, ~p"/accounts")
    refute has_element?(view, icon)

    send(view.pid, {:banking_sync_started, connection.id})
    assert has_element?(view, icon)
    assert has_element?(view, "#sync-now-#{connection.id}[disabled]")
    assert view |> element("#sync-now-#{connection.id}") |> render() =~ ~r/0:0\d/

    send(view.pid, {:banking_synced, connection.id})
    refute has_element?(view, icon)
  end

  test "shows a sync that was queued before the page opened", %{conn: conn, scope: scope} do
    connection = connect!(scope)
    {:ok, _job} = Banking.request_sync(scope, connection)

    {:ok, view, _html} = live(conn, ~p"/accounts")

    assert has_element?(view, "#sync-now-#{connection.id} [class*='animate-spin']")
  end

  test "disconnects a connection without deleting the account", %{
    conn: conn,
    scope: scope
  } do
    connection = connect!(scope)

    {:ok, view, _html} = live(conn, ~p"/accounts")
    view |> element("#disconnect-#{connection.id}") |> render_click()

    assert render(view) =~ "Getrennt"
    assert Banking.get_connection!(scope, connection.id).status == "revoked"
  end

  test "removes a disconnected connection without accounts", %{conn: conn, scope: scope} do
    connection = connect!(scope)

    empty =
      bank_connection_fixture(scope, %{
        provider: "stub",
        aspsp_name: "Wise",
        status: "revoked"
      })

    {:ok, view, _html} = live(conn, ~p"/accounts")

    # Connections that still hold accounts cannot be removed.
    refute has_element?(view, "#remove-connection-#{connection.id}")

    view |> element("#remove-connection-#{empty.id}") |> render_click()

    refute has_element?(view, "#remove-connection-#{empty.id}")
    assert Repo.get(BankConnection, empty.id) == nil
  end

  test "reconnect starts a new authorization for an expired connection", %{
    conn: conn,
    scope: scope
  } do
    connection = connect!(scope)

    {:ok, connection} =
      connection
      |> BankConnection.sync_changeset(%{status: "expired"})
      |> Repo.update()

    {:ok, view, _html} = live(conn, ~p"/accounts")

    assert {:error, {:redirect, %{to: url}}} =
             view |> element("#reconnect-#{connection.id}") |> render_click()

    assert url =~ "https://bank.example/auth"
  end

  test "shows a FinTS connection without PSD2 actions", %{conn: conn, scope: scope} do
    payload = %{
      "bank" => "dkb",
      "bank_name" => "DKB",
      "blz" => "12030000",
      "fetched_at" => "2026-11-10T09:00:00Z",
      "accounts" => [
        %{
          "iban" => "DE54500105173424724776",
          "accountnumber" => "123",
          "balance" => %{"amount" => "100.00", "currency" => "EUR", "date" => "2026-11-10"},
          "transactions" => []
        }
      ]
    }

    assert {:ok, summary} =
             LedgerImport.import_payload(scope, payload,
               provider: "fints",
               source: "fints_elixir",
               profile: "dkb"
             )

    {:ok, view, html} = live(conn, ~p"/accounts")

    assert html =~ "FinTS"
    assert has_element?(view, "#bank-connection-#{summary.connection_id}")
    assert has_element?(view, "#sync-fints-#{summary.connection_id}")
    assert has_element?(view, "#sync-fints-history-#{summary.connection_id}")
    refute has_element?(view, "#sync-now-#{summary.connection_id}")
    refute has_element?(view, "#reconnect-#{summary.connection_id}")
    assert has_element?(view, "#disconnect-#{summary.connection_id}")
  end

  test "offers to forget a cached FinTS PIN", %{conn: conn, scope: scope} do
    payload = %{
      "bank" => "dkb",
      "bank_name" => "DKB",
      "blz" => "12030000",
      "fetched_at" => "2026-11-10T09:00:00Z",
      "accounts" => []
    }

    assert {:ok, summary} =
             LedgerImport.import_payload(scope, payload,
               provider: "fints",
               source: "fints_elixir",
               profile: "dkb"
             )

    {:ok, view, _html} = live(conn, ~p"/accounts")
    refute has_element?(view, "#forget-pin-#{summary.connection_id}")

    PinCache.put({scope.user.id, "dkb"}, "4711")
    on_exit(fn -> PinCache.delete({scope.user.id, "dkb"}) end)

    {:ok, view, _html} = live(conn, ~p"/accounts")
    view |> element("#forget-pin-#{summary.connection_id}") |> render_click()

    refute has_element?(view, "#forget-pin-#{summary.connection_id}")
    refute Banking.fints_pin_cached?(scope, "dkb")
  end

  test "warns and offers reconnect when the consent is expiring", %{conn: conn, scope: scope} do
    connection = connect!(scope)
    expires = DateTime.add(DateTime.utc_now(), 3, :day) |> DateTime.truncate(:second)

    {:ok, connection} =
      connection
      |> BankConnection.complete_changeset(%{consent_valid_until: expires})
      |> Repo.update()

    {:ok, view, html} = live(conn, ~p"/accounts")

    assert html =~ "läuft bald ab"
    assert has_element?(view, "#reconnect-#{connection.id}")
  end
end
