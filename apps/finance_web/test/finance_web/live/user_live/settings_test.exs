defmodule FinanceWeb.UserLive.SettingsTest do
  use FinanceWeb.ConnCase, async: false

  alias Finance.Accounts
  import Phoenix.LiveViewTest
  import Finance.AccountsFixtures

  describe "legacy settings page" do
    test "redirects to the preferences page", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/einstellungen/konto"}}} =
               conn
               |> log_in_user(user_fixture())
               |> live(~p"/users/settings")
    end

    test "redirects if user is not logged in", %{conn: conn} do
      assert {:error, redirect} = live(conn, ~p"/users/settings")

      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/users/log-in"
      assert %{"error" => "Du musst dich anmelden, um diese Seite aufzurufen."} = flash
    end
  end

  describe "confirm email" do
    setup %{conn: conn} do
      user = user_fixture()
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{conn: log_in_user(conn, user), token: token, email: email, user: user}
    end

    test "updates the user email once", %{conn: conn, user: user, token: token, email: email} do
      {:error, redirect} = live(conn, ~p"/users/settings/confirm-email/#{token}")

      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/einstellungen/konto"
      assert %{"info" => message} = flash
      assert message == "E-Mail-Adresse geändert."
      refute Accounts.get_user_by_email(user.email)
      assert Accounts.get_user_by_email(email)

      # use confirm token again
      {:error, redirect} = live(conn, ~p"/users/settings/confirm-email/#{token}")
      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/einstellungen/konto"
      assert %{"error" => message} = flash
      assert message == "Der Bestätigungslink ist ungültig oder abgelaufen."
    end

    test "does not update email with invalid token", %{conn: conn, user: user} do
      {:error, redirect} = live(conn, ~p"/users/settings/confirm-email/oops")
      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/einstellungen/konto"
      assert %{"error" => message} = flash
      assert message == "Der Bestätigungslink ist ungültig oder abgelaufen."
      assert Accounts.get_user_by_email(user.email)
    end

    test "redirects if user is not logged in", %{token: token} do
      conn = build_conn()
      {:error, redirect} = live(conn, ~p"/users/settings/confirm-email/#{token}")
      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/users/log-in"
      assert %{"error" => message} = flash
      assert message == "Du musst dich anmelden, um diese Seite aufzurufen."
    end
  end
end
