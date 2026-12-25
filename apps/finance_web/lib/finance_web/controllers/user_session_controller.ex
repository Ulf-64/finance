defmodule FinanceWeb.UserSessionController do
  use FinanceWeb, :controller

  alias Finance.Accounts
  alias FinanceWeb.LoginThrottle
  alias FinanceWeb.UserAuth

  def create(conn, params) do
    create(conn, params, "Willkommen zurück!")
  end

  # email + password login
  defp create(conn, %{"user" => user_params}, info) do
    %{"email" => email, "password" => password} = user_params
    throttle_key = {:login, String.downcase(email)}

    with :ok <- LoginThrottle.check(throttle_key),
         %Accounts.User{} = user <- Accounts.get_user_by_email_and_password(email, password) do
      LoginThrottle.reset(throttle_key)

      conn
      |> put_flash(:info, info)
      |> UserAuth.log_in_user(user, user_params)
    else
      {:error, :throttled} ->
        conn
        |> put_flash(:error, LoginThrottle.message())
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/users/log-in")

      nil ->
        LoginThrottle.fail(throttle_key)

        # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
        conn
        |> put_flash(:error, "Ungültige E-Mail oder ungültiges Passwort")
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def update_password(conn, %{"user" => user_params} = params) do
    user = conn.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)
    {:ok, {_user, expired_tokens}} = Accounts.update_user_password(user, user_params)

    # disconnect all existing LiveViews with old sessions
    UserAuth.disconnect_sessions(expired_tokens)

    conn
    |> put_session(:user_return_to, ~p"/einstellungen/konto")
    |> create(params, "Passwort geändert.")
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Erfolgreich abgemeldet.")
    |> UserAuth.log_out_user()
  end
end
