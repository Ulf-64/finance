defmodule FinanceWeb.HotkeysTest do
  use FinanceWeb.ConnCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.BankingFixtures
  import Finance.TransactionsFixtures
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

  test "pages with help show the panel and h toggles it", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#hotkeys [data-hotkey='h'][data-click='help-toggle']")
    assert has_element?(view, "button#help-toggle")
    assert has_element?(view, "#help-panel #help-content h1")
  end

  test "sub-pages show their own help, not their nav entry's", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/payments/recipients")

    assert has_element?(view, "#help-content h1", "Empfänger")
    refute has_element?(view, "#help-content h1", "Zahlungen")
  end

  test "pages without navigation have no help button" do
    {:ok, view, _html} = live(build_conn(), ~p"/users/log-in")

    refute has_element?(view, "#help-toggle")
  end

  test "the shortcut targets exist on the transactions page", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/transactions")

    assert has_element?(view, "input#transaction-search")
    assert has_element?(view, "button#new-transaction")
  end

  test "the list shortcuts find their targets in the details column", %{conn: conn, scope: scope} do
    transaction = transaction_fixture(scope, %{booking_date: Date.utc_today()})
    {:ok, view, _html} = live(conn, ~p"/transactions")

    assert has_element?(view, "#hotkeys [data-hotkey='j|ArrowDown'][data-list='next']")

    assert has_element?(
             view,
             "#transactions > [data-id='#{transaction.id}'] #open-#{transaction.id}"
           )

    view |> element("#open-#{transaction.id}") |> render_click()

    assert has_element?(view, "#transaction-details[data-id='#{transaction.id}']")
    assert has_element?(view, "#group-select-#{transaction.id}")
    assert has_element?(view, "#edit-tags-#{transaction.id}")
    assert has_element?(view, "#add-note-#{transaction.id}")
    assert has_element?(view, "#split-#{transaction.id}")
  end

  test "s enqueues a sync for the PSD2 connections from any page", %{conn: conn, scope: scope} do
    connection = bank_connection_fixture(scope, %{provider: "stub", status: "active"})
    {:ok, view, _html} = live(conn, ~p"/reports")

    render_hook(view, "hotkey_sync_all", %{})

    assert_enqueued(worker: SyncWorker, args: %{connection_id: connection.id})
    assert render(view) =~ "Synchronisation für 1 Verbindung gestartet."
  end
end
