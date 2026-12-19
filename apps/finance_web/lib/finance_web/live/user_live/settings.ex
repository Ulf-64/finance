defmodule FinanceWeb.UserLive.Settings do
  @moduledoc """
  Legacy account settings path.

  The email and password forms now live in `FinanceWeb.SettingsLive`; this
  module keeps `/users/settings` working as a redirect and handles the email
  confirmation links.
  """

  use FinanceWeb, :live_view

  alias Finance.Accounts

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    socket =
      case Accounts.update_user_email(socket.assigns.current_scope.user, token) do
        {:ok, _user} ->
          put_flash(socket, :info, "E-Mail-Adresse geändert.")

        {:error, _} ->
          put_flash(socket, :error, "Der Bestätigungslink ist ungültig oder abgelaufen.")
      end

    {:ok, push_navigate(socket, to: ~p"/einstellungen/konto")}
  end

  def mount(_params, _session, socket) do
    {:ok, push_navigate(socket, to: ~p"/einstellungen/konto")}
  end

  @impl true
  def render(assigns), do: ~H""
end
