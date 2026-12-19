defmodule FinanceWeb.LogLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    path = Path.join(System.tmp_dir!(), "finance_log_live_test_#{System.unique_integer()}.log")

    original_log = Application.get_env(:finance, :log_file)
    original_admins = Application.get_env(:finance_web, :maintenance_admin_emails)
    Application.put_env(:finance, :log_file, path)

    on_exit(fn ->
      File.rm(path)
      Application.put_env(:finance, :log_file, original_log)
      Application.put_env(:finance_web, :maintenance_admin_emails, original_admins)
    end)

    %{path: path}
  end

  describe "access" do
    setup :register_and_log_in_user

    test "redirects users outside the admin allowlist", %{conn: conn} do
      Application.put_env(:finance_web, :maintenance_admin_emails, [])

      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, ~p"/interna/log")
    end
  end

  describe "log view" do
    setup :register_and_log_in_user

    test "shows the log file content", %{conn: conn, path: path} do
      File.write!(path, "first line\nsecond line\n")

      {:ok, view, _html} = live(conn, ~p"/interna/log")

      assert has_element?(view, "#log-content", "second line")
      refute has_element?(view, "#log-truncated")
    end

    test "reload picks up new entries", %{conn: conn, path: path} do
      File.write!(path, "old entry\n")
      {:ok, view, _html} = live(conn, ~p"/interna/log")

      File.write!(path, "new entry\n", [:append])
      view |> element("#log-reload") |> render_click()

      assert has_element?(view, "#log-content", "new entry")
    end

    test "shows only the end of a large file", %{conn: conn, path: path} do
      File.write!(path, String.duplicate("filler line\n", 50_000) <> "last line\n")

      {:ok, view, _html} = live(conn, ~p"/interna/log")

      assert has_element?(view, "#log-truncated")
      assert has_element?(view, "#log-content", "last line")
    end

    test "reports a missing file", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/interna/log")

      assert has_element?(view, "#log-error")
    end
  end
end
