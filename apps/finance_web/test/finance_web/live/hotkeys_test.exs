defmodule FinanceWeb.HotkeysTest do
  use FinanceWeb.ConnCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.BankingFixtures
  import Phoenix.LiveViewTest

  alias Finance.Banking.SyncWorker

  setup :register_and_log_in_user

  test "every app page carries the shortcut table", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#hotkeys[phx-hook=Hotkeys]")
    assert has_element?(view, "#hotkeys [data-hotkey='g t'][data-navigate='/transactions']")

    assert has_element?(
             view,
             "#hotkeys [data-hotkey='/'][data-path='/transactions'][data-focus='transaction-search']"
           )

    assert has_element?(
             view,
             "#hotkeys [data-hotkey='u'][data-path='/payments'][data-click='new-payment']"
           )
  end

  test "the shortcut targets exist on the transactions page", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/transactions")

    assert has_element?(view, "input#transaction-search")
    assert has_element?(view, "button#new-transaction")
  end

  test "s enqueues a sync for the PSD2 connections from any page", %{conn: conn, scope: scope} do
    connection = bank_connection_fixture(scope, %{provider: "stub", status: "active"})
    {:ok, view, _html} = live(conn, ~p"/reports")

    render_hook(view, "hotkey_sync_all", %{})

    assert_enqueued(worker: SyncWorker, args: %{connection_id: connection.id})
    assert render(view) =~ "Synchronisation für 1 Verbindung gestartet."
  end
end
