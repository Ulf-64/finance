defmodule FinanceWeb.DemoGuard do
  @moduledoc """
  Keeps a demo instance (`DEMO_MODE=true`, see `Finance.Demo`) away from
  everything that reaches outside or lets one visitor lock out the next:
  bank connections, payments, uploads, MCP, notifications and account or
  security settings.

  Works on both paths into a page: as a plug for HTTP requests and as an
  `on_mount` hook for live navigation, which never passes the router's plugs.
  Without demo mode both are no-ops.
  """

  use FinanceWeb, :verified_routes

  @blocked [
    "/users/register",
    "/users/settings",
    "/users/update-password",
    "/accounts/connect",
    "/payments",
    "/banking/callback",
    "/statements",
    "/transactions/import",
    "/einstellungen/sicherheit",
    "/einstellungen/konto",
    "/einstellungen/zahlungen",
    "/einstellungen/benachrichtigungen",
    "/mcp"
  ]

  # The same pages as LiveViews. Live navigation reaches them without the
  # router's plugs, and checking the module stops them before `mount` runs.
  @blocked_views [
    FinanceWeb.UserLive.Registration,
    FinanceWeb.UserLive.Settings,
    FinanceWeb.ConnectLive,
    FinanceWeb.PaymentsLive,
    FinanceWeb.PaymentTemplateLive,
    FinanceWeb.StandingOrderLive,
    FinanceWeb.DirectDebitLive,
    FinanceWeb.MandateLive,
    FinanceWeb.RecipientLive,
    FinanceWeb.StatementLive,
    FinanceWeb.StatementSettingsLive,
    FinanceWeb.TransactionImportLive,
    FinanceWeb.MoneyMoneyImportLive
  ]

  @blocked_settings [:sicherheit, :konto, :zahlungen, :benachrichtigungen]

  # Events that upload files or reach the network, wherever they appear. The
  # pages hide their controls in demo mode; this catches crafted events.
  @blocked_events ~w(save_upload fetch_catalog create_mcp_token hotkey_sync_all fetch_logo_url)

  @message "In der Demo nicht verfügbar."

  @doc "Whether `path` is closed in demo mode."
  def blocked?(path) when is_binary(path) do
    Enum.any?(@blocked, &(path == &1 or String.starts_with?(path, &1 <> "/")))
  end

  ## Plug

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      not Finance.Demo.enabled?() or not blocked?(conn.request_path) ->
        conn

      String.starts_with?(conn.request_path, "/mcp") ->
        conn |> Plug.Conn.send_resp(404, "Not Found") |> Plug.Conn.halt()

      true ->
        conn
        |> Phoenix.Controller.put_flash(:error, @message)
        |> Phoenix.Controller.redirect(to: fallback(conn.assigns[:current_scope]))
        |> Plug.Conn.halt()
    end
  end

  ## LiveView

  def on_mount(:default, _params, _session, socket) do
    demo? = Finance.Demo.enabled?()
    socket = Phoenix.Component.assign(socket, :demo_mode?, demo?)

    cond do
      not demo? ->
        {:cont, socket}

      blocked_view?(socket.view, socket.assigns[:live_action]) ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, @message)
         |> Phoenix.LiveView.push_navigate(to: fallback(socket.assigns[:current_scope]))}

      true ->
        {:cont, Phoenix.LiveView.attach_hook(socket, :demo_guard, :handle_event, &guard_event/3)}
    end
  end

  @doc "Whether the LiveView `view` with `action` is closed in demo mode."
  def blocked_view?(FinanceWeb.SettingsLive, action), do: action in @blocked_settings
  def blocked_view?(view, _action), do: view in @blocked_views

  defp guard_event(event, _params, socket) when event in @blocked_events do
    {:halt, Phoenix.LiveView.put_flash(socket, :error, @message)}
  end

  defp guard_event(_event, _params, socket), do: {:cont, socket}

  defp fallback(%{user: %{}}), do: ~p"/dashboard"
  defp fallback(_scope), do: ~p"/users/log-in"
end
