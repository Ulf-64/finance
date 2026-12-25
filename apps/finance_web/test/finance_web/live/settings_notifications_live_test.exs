defmodule FinanceWeb.SettingsNotificationsLiveTest do
  # Not async: mutates the globally configured Telegram env.
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Notifications

  setup :register_and_log_in_user

  setup do
    # Keep a developer's real bot out of the tests.
    Application.put_env(:finance, :telegram, [])
    on_exit(fn -> Application.delete_env(:finance, :telegram) end)
  end

  test "the tab shows the Telegram form", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen")

    view |> element("#settings-tab-benachrichtigungen") |> render_click()

    assert_patch(view, ~p"/einstellungen/benachrichtigungen")
    assert has_element?(view, "#telegram-form")
    assert view |> element("#telegram-status") |> render() =~ "Nicht eingerichtet"
  end

  test "non-admins can neither save nor test the shared channel", %{conn: conn} do
    original = Application.get_env(:finance_web, :maintenance_admin_emails)
    Application.put_env(:finance_web, :maintenance_admin_emails, [])
    on_exit(fn -> Application.put_env(:finance_web, :maintenance_admin_emails, original) end)

    {:ok, view, _html} = live(conn, ~p"/einstellungen/benachrichtigungen")
    refute has_element?(view, "#telegram-form")

    # Crafted events must be rejected even though the form is hidden.
    assert render_hook(view, "save_telegram", %{
             "telegram_channel" => %{"enabled" => "true", "bot_token" => "1:x", "chat_id" => "1"}
           }) =~ "Nur Administratoren"

    assert render_hook(view, "test_telegram", %{}) =~ "Nur Administratoren"
    assert Notifications.get_telegram_channel().id == nil
  end

  test "saves the channel without echoing the token", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/benachrichtigungen")

    html =
      view
      |> form("#telegram-form", %{
        "telegram_channel" => %{
          "enabled" => "true",
          "bot_token" => "123456:secret-token",
          "chat_id" => "987654"
        }
      })
      |> render_submit()

    assert html =~ "Telegram gespeichert."
    refute html =~ "secret-token"
    assert view |> element("#telegram-status") |> render() =~ "Aktiv"

    channel = Notifications.get_telegram_channel()
    assert channel.bot_token == "123456:secret-token"
    assert channel.chat_id == "987654"
  end

  test "shows validation errors", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/benachrichtigungen")

    view
    |> form("#telegram-form", %{
      "telegram_channel" => %{"enabled" => "true", "bot_token" => "", "chat_id" => ""}
    })
    |> render_submit()

    assert has_element?(view, "#telegram-form .hero-exclamation-circle-mini")
    assert Notifications.get_telegram_channel().id == nil
  end

  test "the test button explains a missing setup", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/benachrichtigungen")

    assert view |> element("#test-telegram") |> render_click() =~
             "Telegram ist nicht eingerichtet oder ausgeschaltet."
  end
end
