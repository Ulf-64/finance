defmodule FinanceWeb.Hotkeys do
  @moduledoc """
  Server side of the global keyboard shortcuts (the `Hotkeys` hook in
  `app.js`, mounted by `Layouts.app`). Navigation and focusing happen in the
  browser; only "sync all connections" needs the server, so every LiveView
  handles that event here.
  """

  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    {:cont, attach_hook(socket, :hotkeys, :handle_event, &handle_event/3)}
  end

  defp handle_event("hotkey_sync_all", _params, socket) do
    socket =
      case socket.assigns[:current_scope] do
        %{user: %{}} = scope ->
          case Finance.Banking.request_sync_all(scope) do
            0 ->
              put_flash(socket, :info, "Keine Verbindung lässt sich ohne PIN oder TAN abrufen.")

            1 ->
              put_flash(socket, :info, "Synchronisation für 1 Verbindung gestartet.")

            n ->
              put_flash(socket, :info, "Synchronisation für #{n} Verbindungen gestartet.")
          end

        _ ->
          socket
      end

    {:halt, socket}
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}
end
