defmodule FinanceWeb.ErrorTrackerDashboardTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    original = Application.get_env(:finance_web, :maintenance_admin_emails)
    on_exit(fn -> Application.put_env(:finance_web, :maintenance_admin_emails, original) end)
    :ok
  end

  describe "access" do
    setup :register_and_log_in_user

    test "renders the dashboard for an admin", %{conn: conn} do
      assert {:ok, _view, _html} = live(conn, "/interna/errors")
    end

    test "redirects users outside the admin allowlist", %{conn: conn} do
      Application.put_env(:finance_web, :maintenance_admin_emails, [])

      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, "/interna/errors")
    end
  end

  test "redirects anonymous visitors to the login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, "/interna/errors")
  end
end
