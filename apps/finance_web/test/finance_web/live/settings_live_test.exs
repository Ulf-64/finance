defmodule FinanceWeb.SettingsLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.AccountsFixtures

  alias Finance.Accounts
  alias Finance.Settings

  setup :register_and_log_in_user

  test "renders the four tabs", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/einstellungen")

    assert html =~ "Einstellungen"
    assert has_element?(view, "#settings-tab-allgemein")
    assert has_element?(view, "#settings-tab-sicherheit")
    assert has_element?(view, "#settings-tab-zahlungen")
    assert has_element?(view, "#settings-tab-konto")
    assert has_element?(view, "#settings-allgemein")
  end

  test "switches tabs with a patch", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen")

    html = view |> element("#settings-tab-zahlungen") |> render_click()

    assert html =~ "Standardaktion"
    assert has_element?(view, "#settings-zahlungen")
    assert_patch(view, ~p"/einstellungen/zahlungen")
  end

  test "saves the automatic refresh switch", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen")

    html =
      view
      |> form("#settings-allgemein", %{
        "user_setting" => %{"auto_refresh_accounts" => "false"}
      })
      |> render_submit()

    assert html =~ "Einstellungen gespeichert."
    refute Settings.get_settings(scope).auto_refresh_accounts
  end

  test "saves the payment defaults", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/zahlungen")

    view
    |> form("#settings-zahlungen", %{
      "user_setting" => %{
        "save_in_outbox" => "false",
        "send_with_double_click" => "true"
      }
    })
    |> render_submit()

    settings = Settings.get_settings(scope)
    refute settings.save_in_outbox
    assert settings.send_with_double_click
  end

  test "saving the lock switches reloads the page", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/sicherheit")

    assert {:error, {:redirect, %{to: "/einstellungen/sicherheit"}}} =
             view
             |> form("#settings-sicherheit", %{
               "user_setting" => %{
                 "lock_on_inactivity" => "true",
                 "lock_after_minutes" => "30",
                 "lock_on_hidden" => "false"
               }
             })
             |> render_submit()

    settings = Settings.get_settings(scope)
    assert settings.lock_after_minutes == 30
    refute settings.lock_on_hidden
  end

  test "rejects an invalid lock timeout", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/sicherheit")

    html =
      view
      |> form("#settings-sicherheit", %{
        "user_setting" => %{
          "lock_on_inactivity" => "true",
          "lock_after_minutes" => "0",
          "lock_on_hidden" => "true"
        }
      })
      |> render_submit()

    assert html =~ "must be greater than 0"
    assert Settings.get_settings(scope).lock_after_minutes == 15
  end

  test "the lock hook follows the saved timeout", %{conn: conn, scope: scope} do
    {:ok, _} =
      Settings.update_settings(scope, %{
        "lock_after_minutes" => "30",
        "lock_on_inactivity" => "true",
        "lock_on_hidden" => "true"
      })

    html = conn |> get(~p"/dashboard") |> html_response(200)

    assert html =~ ~s(data-timeout="#{30 * 60_000}")
    assert html =~ ~s(data-lock-on-hidden="true")
  end

  test "disabling both locks removes the hook", %{conn: conn, scope: scope} do
    {:ok, _} =
      Settings.update_settings(scope, %{
        "lock_on_inactivity" => "false",
        "lock_on_hidden" => "false"
      })

    html = conn |> get(~p"/dashboard") |> html_response(200)

    refute html =~ ~s(id="session-lock")
  end

  describe "MCP tokens" do
    test "creates a token, shows it once and revokes it", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/sicherheit")
      refute has_element?(view, "#new-mcp-token")

      view |> element("#create-mcp-token") |> render_click()

      token =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#new-mcp-token code")
        |> Enum.at(0)
        |> LazyHTML.text()
        |> String.trim()

      assert Accounts.get_user_by_mcp_token(token).id == user.id
      [mcp_token] = Accounts.list_mcp_tokens(user)
      assert has_element?(view, "#mcp-token-#{mcp_token.id}")

      view |> element("#delete-mcp-token-#{mcp_token.id}") |> render_click()

      refute Accounts.get_user_by_mcp_token(token)
      refute has_element?(view, "#mcp-token-#{mcp_token.id}")
      refute has_element?(view, "#new-mcp-token")
    end

    test "creates a token with write access on request", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/sicherheit")

      view |> element("#create-mcp-write-token") |> render_click()

      token =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#new-mcp-token code")
        |> Enum.at(0)
        |> LazyHTML.text()
        |> String.trim()

      assert {:ok, %{id: user_id}, true} = Accounts.verify_mcp_token(token)
      assert user_id == user.id
      [mcp_token] = Accounts.list_mcp_tokens(user)
      assert has_element?(view, "#mcp-token-#{mcp_token.id}", "Lesen und schreiben")
    end
  end

  describe "account tab" do
    test "renders the email and password forms", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      assert has_element?(view, "#email_form")
      assert has_element?(view, "#password_form")
      assert has_element?(view, "#email_form", "E-Mail ändern")
      assert has_element?(view, "#password_form", "Passwort speichern")
    end

    test "asks for a fresh login when sudo mode expired", %{conn: _conn} do
      user = user_fixture()

      conn =
        log_in_user(build_conn(), user,
          token_authenticated_at: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -11, :minute)
        )

      {:ok, view, html} = live(conn, ~p"/einstellungen/konto")

      assert html =~ "Erneut anmelden"
      refute has_element?(view, "#email_form")
      refute has_element?(view, "#password_form")
    end

    test "updates the email", %{conn: conn, user: user} do
      new_email = unique_user_email()

      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      result =
        view
        |> form("#email_form", %{"user" => %{"email" => new_email}})
        |> render_submit()

      assert result =~ "Bestätigungslink"
      assert Accounts.get_user_by_email(user.email)
    end

    test "renders email errors on change", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      result =
        view
        |> element("#email_form")
        |> render_change(%{"action" => "update_email", "user" => %{"email" => "with spaces"}})

      assert result =~ "E-Mail ändern"
      assert result =~ "must have the @ sign and no spaces"
    end

    test "renders email errors on submit", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      result =
        view
        |> form("#email_form", %{"user" => %{"email" => user.email}})
        |> render_submit()

      assert result =~ "E-Mail ändern"
      assert result =~ "did not change"
    end

    test "updates the password", %{conn: conn, user: user} do
      new_password = valid_user_password()

      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      form =
        form(view, "#password_form", %{
          "user" => %{
            "email" => user.email,
            "password" => new_password,
            "password_confirmation" => new_password
          }
        })

      render_submit(form)

      new_password_conn = follow_trigger_action(form, conn)

      assert redirected_to(new_password_conn) == ~p"/einstellungen/konto"
      assert get_session(new_password_conn, :user_token) != get_session(conn, :user_token)

      assert Phoenix.Flash.get(new_password_conn.assigns.flash, :info) =~
               "Passwort geändert."

      assert Accounts.get_user_by_email_and_password(user.email, new_password)
    end

    test "renders password errors on change", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      result =
        view
        |> element("#password_form")
        |> render_change(%{
          "user" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })

      assert result =~ "Passwort speichern"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end

    test "renders password errors on submit", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/einstellungen/konto")

      result =
        view
        |> form("#password_form", %{
          "user" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })
        |> render_submit()

      assert result =~ "Passwort speichern"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end
  end
end
