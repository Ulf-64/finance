defmodule FinanceWeb.SessionLockTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  test "renders the lock hook on authenticated pages", %{conn: conn} do
    html = conn |> get(~p"/dashboard") |> html_response(200)

    assert html =~ ~s(id="session-lock")
    assert html =~ ~s(data-timeout="#{15 * 60_000}")
    refute html =~ "Gesperrt"
  end

  test "redirects a locked session to the lock page", %{conn: conn} do
    conn = put_session(conn, :session_locked, true)

    assert conn |> get(~p"/dashboard") |> redirected_to() == "/users/locked"

    assert {:error, {:redirect, %{to: "/users/locked"}}} = live(conn, ~p"/dashboard")
  end

  test "marks unlocked pages as not cacheable", %{conn: conn} do
    conn = get(conn, ~p"/dashboard")

    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  test "blocks data downloads while locked", %{conn: conn} do
    conn = conn |> put_session(:session_locked, true) |> get(~p"/transactions.csv")

    assert redirected_to(conn) == "/users/locked"
  end

  test "renders the lock page while locked", %{conn: conn} do
    conn = put_session(conn, :session_locked, true)

    {:ok, _view, html} = live(conn, ~p"/users/locked")

    assert html =~ "Gesperrt"
    assert html =~ "Entsperren"
  end

  test "the lock page shows the decorative banknote animation", %{conn: conn} do
    conn = put_session(conn, :session_locked, true)

    {:ok, view, _html} = live(conn, ~p"/users/locked")

    assert has_element?(view, "#money-rain[aria-hidden=true] .money-rain-note")
    assert has_element?(view, "#session-unlock-form")
  end

  test "leaves the lock page when the session is not locked", %{conn: conn} do
    conn = put_session(conn, :session_locked_return_to, "/transactions")

    assert {:error, {:live_redirect, %{to: "/transactions"}}} = live(conn, ~p"/users/locked")
  end

  test "does not render the lock hook without a session" do
    html = build_conn() |> get(~p"/users/log-in") |> html_response(200)

    refute html =~ "session-lock"
  end

  test "keeps a tab marker and locks a new tab", %{conn: conn} do
    html = conn |> get(~p"/dashboard") |> html_response(200)

    assert html =~ "finance:tab-session"
    assert html =~ "/users/session-lock"
    assert html =~ "finance:tabs"
  end

  test "sets the tab marker on public pages without locking them" do
    html = build_conn() |> get(~p"/users/log-in") |> html_response(200)

    assert html =~ "finance:tab-session"
    refute html =~ "finance:tabs"
  end
end
