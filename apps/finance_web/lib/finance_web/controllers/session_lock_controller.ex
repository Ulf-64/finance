defmodule FinanceWeb.SessionLockController do
  use FinanceWeb, :controller

  alias Finance.Accounts
  alias FinanceWeb.LoginThrottle

  @doc """
  Locks the session and remembers the page to return to after unlocking.

  Called by the `SessionLock` hook when the UI has been idle or the tab was
  hidden (minimized, screen saver, system lock), and by the root layout when a
  document belongs to a new tab or window. The lock lives in the session, so
  every subsequent request is answered with the lock page.

  The hook posts and expects an empty response. A full page load (a new tab in
  the browser or the macOS host closing its window) uses GET and is redirected
  to the lock page, so the lock is in place before any data is shown.
  """
  def lock(conn, params) do
    conn =
      conn
      |> FinanceWeb.UserAuth.rotate_session_token()
      |> put_session(:session_locked, true)
      |> put_session(:session_locked_return_to, local_path(params["return_to"]))

    if conn.method == "GET" do
      redirect(conn, to: ~p"/users/locked")
    else
      send_resp(conn, :no_content, "")
    end
  end

  @doc """
  Unlocks the session after verifying the user's password.
  """
  def unlock(conn, %{"password" => password}) do
    user = conn.assigns.current_scope.user
    throttle_key = {:unlock, user.id}

    with :ok <- LoginThrottle.check(throttle_key),
         %Accounts.User{} <- Accounts.get_user_by_email_and_password(user.email, password) do
      LoginThrottle.reset(throttle_key)

      conn
      |> put_session(:session_locked, false)
      |> delete_session(:session_locked_return_to)
      |> redirect(to: return_to(conn))
    else
      {:error, :throttled} ->
        conn
        |> put_flash(:error, LoginThrottle.message())
        |> redirect(to: ~p"/users/locked")

      nil ->
        LoginThrottle.fail(throttle_key)

        conn
        |> put_flash(:error, "Falsches Passwort.")
        |> redirect(to: ~p"/users/locked")
    end
  end

  def unlock(conn, _params) do
    conn
    |> put_flash(:error, "Bitte gib dein Passwort ein.")
    |> redirect(to: ~p"/users/locked")
  end

  defp return_to(conn), do: get_session(conn, :session_locked_return_to) || ~p"/dashboard"

  # Only local paths are accepted, so the target can never leave the app.
  defp local_path(path) when is_binary(path) do
    if String.starts_with?(path, "/") and not String.starts_with?(path, "//") do
      path
    else
      ~p"/dashboard"
    end
  end

  defp local_path(_path), do: ~p"/dashboard"
end
