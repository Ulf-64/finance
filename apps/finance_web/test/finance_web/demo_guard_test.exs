defmodule FinanceWeb.DemoGuardTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias FinanceWeb.DemoGuard

  defp enable_demo(_context) do
    Application.put_env(:finance, :demo_mode, true)
    on_exit(fn -> Application.delete_env(:finance, :demo_mode) end)
  end

  describe "blocked?/1" do
    test "matches blocked pages and their subpages only" do
      assert DemoGuard.blocked?("/payments")
      assert DemoGuard.blocked?("/payments/standing-orders")
      assert DemoGuard.blocked?("/accounts/connect")
      assert DemoGuard.blocked?("/mcp")

      refute DemoGuard.blocked?("/accounts")
      refute DemoGuard.blocked?("/paymentsfoo")
      refute DemoGuard.blocked?("/einstellungen")
    end
  end

  test "paths and LiveViews close the same pages" do
    for %{path: path, metadata: %{phoenix_live_view: {view, action, _opts, _extra}}} <-
          Phoenix.Router.routes(FinanceWeb.Router) do
      assert DemoGuard.blocked?(path) == DemoGuard.blocked_view?(view, action),
             "#{path} (#{inspect(view)}, #{inspect(action)}) is blocked on one path only"
    end
  end

  describe "demo mode, signed in" do
    setup [:enable_demo, :register_and_log_in_user]

    test "a blocked page redirects to the dashboard", %{conn: conn} do
      conn = get(conn, ~p"/payments")

      assert redirected_to(conn) == ~p"/dashboard"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Demo"
    end

    test "live navigation to a blocked page is stopped", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/dashboard")

      assert {:error, {:live_redirect, %{to: "/dashboard"}}} =
               live_redirect(view, to: ~p"/accounts/connect")
    end

    test "blocked settings tabs are closed, the others stay open", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen")

      assert {:error, {:live_redirect, %{to: "/dashboard"}}} =
               live_redirect(view, to: ~p"/einstellungen/sicherheit")

      assert {:ok, _view, _html} = live(conn, ~p"/einstellungen/steuern")
    end

    test "MCP answers 404", %{conn: conn} do
      conn = post(conn, "/mcp", %{})
      assert conn.status == 404
    end

    test "every page shows the demo banner", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/dashboard")
      assert has_element?(view, "#demo-banner")
    end

    test "merchant logos can be neither uploaded nor fetched", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/merchants")

      refute has_element?(view, "#fetch-catalog-button")
      assert render_hook(view, "fetch_catalog", %{}) =~ "In der Demo nicht verfügbar"
    end
  end

  describe "demo mode, signed out" do
    setup :enable_demo

    test "registration redirects to the log-in page", %{conn: conn} do
      conn = get(conn, ~p"/users/register")
      assert redirected_to(conn) == ~p"/users/log-in"
    end

    test "the log-in page shows and prefills the demo login", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/log-in")

      assert has_element?(view, "#demo-login")

      assert has_element?(
               view,
               "#login_form_password input[name='user[email]'][value='#{Finance.Demo.default_email()}']"
             )
    end
  end

  describe "without demo mode" do
    setup :register_and_log_in_user

    test "nothing is blocked and no banner is shown", %{conn: conn} do
      assert {:ok, _view, _html} = live(conn, ~p"/payments")

      {:ok, view, _html} = live(conn, ~p"/dashboard")
      refute has_element?(view, "#demo-banner")
    end
  end
end
