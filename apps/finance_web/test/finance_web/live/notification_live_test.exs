defmodule FinanceWeb.NotificationLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Notifications

  setup :register_and_log_in_user

  describe "settings" do
    test "renders the form with the defaults", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/benachrichtigungen")

      assert html =~ "Benachrichtigungen"
      assert has_element?(view, "#notification-settings-form")
      assert has_element?(view, "#send-test-notification")
      assert has_element?(view, "#reset-notification-history")
    end

    test "saves switches and reserve", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/benachrichtigungen")

      view
      |> form("#notification-settings-form", %{
        "notification_setting" => %{
          "budget_alerts" => "false",
          "anomaly_alerts" => "true",
          "subscription_alerts" => "true",
          "liquidity_alerts" => "true",
          "liquidity_threshold" => "500",
          "contract_deadline_alerts" => "false",
          "contract_reminder_days" => "45"
        }
      })
      |> render_submit()

      settings = Notifications.get_settings(scope)
      refute settings.budget_alerts
      refute settings.contract_deadline_alerts
      assert settings.contract_reminder_days == 45
      assert settings.anomaly_alerts
      assert Decimal.equal?(settings.liquidity_threshold, Decimal.new("500"))
    end

    test "rejects a non-numeric reserve", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/benachrichtigungen")

      view
      |> form("#notification-settings-form", %{
        "notification_setting" => %{
          "budget_alerts" => "true",
          "anomaly_alerts" => "true",
          "subscription_alerts" => "true",
          "liquidity_alerts" => "true",
          "liquidity_threshold" => "keine Zahl"
        }
      })
      |> render_submit()

      assert Decimal.equal?(
               Notifications.get_settings(scope).liquidity_threshold,
               Decimal.new(0)
             )
    end
  end

  describe "actions" do
    test "the test button reports back", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/benachrichtigungen")

      assert view |> element("#send-test-notification") |> render_click() =~
               "Testnachricht abgeschickt"
    end

    test "resetting clears the dedup history", %{conn: conn, scope: scope} do
      Notifications.run_checks(scope)

      {:ok, view, _html} = live(conn, ~p"/benachrichtigungen")

      assert view |> element("#reset-notification-history") |> render_click() =~
               "Einträge gelöscht"

      assert Notifications.sent_count(scope) == 0
    end
  end
end
