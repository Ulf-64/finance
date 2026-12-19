defmodule FinanceWeb.DatabaseLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Database

  setup do
    dir = Database.backup_dir()
    File.rm_rf!(dir)

    original = Application.get_env(:finance_web, :maintenance_admin_emails)
    on_exit(fn -> Application.put_env(:finance_web, :maintenance_admin_emails, original) end)

    :ok
  end

  describe "access" do
    setup :register_and_log_in_user

    test "renders the maintenance page for an admin", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/einstellungen/datenbank")
      assert html =~ "Datenbank &amp; Sicherung"
    end

    test "redirects users outside the admin allowlist", %{conn: conn} do
      Application.put_env(:finance_web, :maintenance_admin_emails, [])

      assert {:error, {:redirect, %{to: "/dashboard"}}} =
               live(conn, ~p"/einstellungen/datenbank")
    end
  end

  describe "maintenance" do
    setup :register_and_log_in_user

    test "creates and lists a manual backup", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/datenbank")

      html = render_click(view, "backup")

      assert html =~ "Sicherung erstellt"
      assert [%{kind: :manual}] = Database.list_backups()
    end

    test "runs a quick integrity check", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/datenbank")

      html = render_click(view, "check", %{"kind" => "quick"})

      assert html =~ "Schnellprüfung: ok"
    end

    test "reports that encryption is not active", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/einstellungen/datenbank")

      assert html =~ "nicht aktiv"

      html =
        render_submit(view, "change_password", %{
          "database_password" => %{
            "current_password" => "old",
            "new_password" => "new-password",
            "password_confirmation" => "new-password"
          }
        })

      assert html =~ "nicht verschlüsselt"
    end

    test "downloads a backup", %{conn: conn} do
      assert {:ok, _path} = Database.backup(:manual)
      assert [backup] = Database.list_backups()

      conn = get(conn, ~p"/einstellungen/datenbank/backups/#{backup.name}")

      assert conn.status == 200
      assert get_resp_header(conn, "content-disposition") != []
      assert conn.resp_body =~ "SQLite format 3"
    end

    test "denies the backup download outside the allowlist", %{conn: conn} do
      Application.put_env(:finance_web, :maintenance_admin_emails, [])
      assert {:ok, _path} = Database.backup(:manual)
      assert [backup] = Database.list_backups()

      conn = get(conn, ~p"/einstellungen/datenbank/backups/#{backup.name}")

      assert redirected_to(conn) == "/dashboard"
    end
  end
end
