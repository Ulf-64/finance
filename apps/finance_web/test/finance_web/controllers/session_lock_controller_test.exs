defmodule FinanceWeb.SessionLockControllerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.AccountsFixtures
  import Phoenix.LiveViewTest

  describe "POST /users/session-lock" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture())}
    end

    test "persists the lock and the return path", %{conn: conn} do
      conn = post(conn, ~p"/users/session-lock", %{"return_to" => "/transactions?page=2"})

      assert conn.status == 204
      assert get_session(conn, :session_locked) == true
      assert get_session(conn, :session_locked_return_to) == "/transactions?page=2"
    end

    test "falls back to the dashboard for an external return path", %{conn: conn} do
      conn = post(conn, ~p"/users/session-lock", %{"return_to" => "https://example.com/x"})

      assert get_session(conn, :session_locked_return_to) == "/dashboard"
    end
  end

  describe "GET /users/session-lock" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture())}
    end

    test "locks the session and shows the lock page", %{conn: conn} do
      conn = get(conn, ~p"/users/session-lock?#{%{return_to: "/transactions?page=2"}}")

      assert get_session(conn, :session_locked) == true
      assert get_session(conn, :session_locked_return_to) == "/transactions?page=2"
      assert redirected_to(conn) == "/users/locked"
    end
  end

  describe "POST /users/session-unlock" do
    setup %{conn: conn} do
      user = user_fixture() |> set_password()

      conn =
        conn
        |> log_in_user(user)
        |> put_session(:session_locked, true)
        |> put_session(:session_locked_return_to, "/transactions?page=2")

      %{conn: conn}
    end

    test "unlocks with the correct password and returns to the page", %{conn: conn} do
      conn = post(conn, ~p"/users/session-unlock", %{"password" => valid_user_password()})

      assert get_session(conn, :session_locked) == false
      assert get_session(conn, :session_locked_return_to) == nil
      assert redirected_to(conn) == "/transactions?page=2"
    end

    test "keeps the session locked for a wrong password", %{conn: conn} do
      conn = post(conn, ~p"/users/session-unlock", %{"password" => "wrong password"})

      assert get_session(conn, :session_locked) == true
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Falsches Passwort."
      assert redirected_to(conn) == "/users/locked"

      {:ok, _view, html} = live(conn, ~p"/users/locked")
      assert html =~ "Falsches Passwort."
    end
  end

  describe "authentication" do
    test "requires a logged-in user" do
      conn = post(build_conn(), ~p"/users/session-unlock", %{"password" => "x"})

      assert redirected_to(conn) == "/users/log-in"
    end
  end
end
