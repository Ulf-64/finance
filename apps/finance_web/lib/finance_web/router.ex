defmodule FinanceWeb.Router do
  use FinanceWeb, :router

  import FinanceWeb.UserAuth
  import ErrorTracker.Web.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {FinanceWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug FinanceWeb.ContentSecurityPolicy
    plug :fetch_current_scope_for_user
    plug FinanceWeb.DemoGuard
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :mcp do
    plug FinanceWeb.DemoGuard
    plug FinanceWeb.MCPAuth
  end

  pipeline :maintenance_admin do
    plug :require_maintenance_admin
  end

  scope "/", FinanceWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  # Locking and unlocking must stay reachable while the session is locked.
  scope "/", FinanceWeb do
    pipe_through [:browser, :require_authenticated_user]

    get "/users/session-lock", SessionLockController, :lock
    post "/users/session-lock", SessionLockController, :lock
    post "/users/session-unlock", SessionLockController, :unlock

    live_session :session_lock,
      on_mount: [{FinanceWeb.UserAuth, :require_authenticated}] do
      live "/users/locked", SessionLockLive, :show
    end
  end

  scope "/", FinanceWeb do
    pipe_through [:browser, :require_authenticated_user, :require_unlocked_session]

    get "/transactions.csv", TransactionController, :export
    get "/transactions/export/:format", TransactionController, :export
    get "/depots/export/:format", DepotController, :export
    get "/depots/steuern/export/:format", TaxController, :export
    get "/merchants/:key/icon", MerchantIconController, :show
    get "/statements/:id/file", StatementController, :file
    get "/banking/callback", BankingCallbackController, :callback
    get "/payments/callback", PaymentsCallbackController, :callback
    get "/payments/direct-debits/export", DirectDebitController, :export

    live_session :authenticated,
      on_mount: [
        {FinanceWeb.UserAuth, :require_authenticated},
        {FinanceWeb.UserAuth, :require_unlocked}
      ] do
      live "/dashboard", DashboardLive
      live "/transactions", TransactionLive
      live "/transactions/abgleich", MatchLive
      live "/statements", StatementLive
      live "/statements/einstellungen", StatementSettingsLive
      live "/transactions/import", TransactionImportLive
      live "/transactions/import/moneymoney", MoneyMoneyImportLive
      live "/reports", ReportLive
      live "/reports/accounts", AccountReportLive
      live "/reports/categories/:id", CategoryReportLive
      live "/liquiditaet", LiquidityLive
      live "/benachrichtigungen", NotificationLive
      live "/subscriptions", SubscriptionLive
      live "/contracts", ContractLive
      live "/merchants", MerchantLive
      live "/savings", SavingsLive
      live "/categories", CategoryLive
      live "/rules", RuleLive
      live "/accounts", AccountLive
      live "/accounts/connect", ConnectLive
      live "/payments", PaymentsLive
      live "/payments/templates", PaymentTemplateLive
      live "/payments/standing-orders", StandingOrderLive
      live "/payments/direct-debits", DirectDebitLive
      live "/payments/mandates", MandateLive
      live "/payments/recipients", RecipientLive
      live "/depots", DepotLive
      live "/depots/steuern", TaxLive
      live "/einstellungen", SettingsLive, :allgemein
      live "/einstellungen/sicherheit", SettingsLive, :sicherheit
      live "/einstellungen/zahlungen", SettingsLive, :zahlungen
      live "/einstellungen/steuern", SettingsLive, :steuern
      live "/einstellungen/benachrichtigungen", SettingsLive, :benachrichtigungen
      live "/einstellungen/konto", SettingsLive, :konto
    end

    live_session :interna,
      on_mount: [
        {FinanceWeb.UserAuth, :require_authenticated},
        {FinanceWeb.UserAuth, :require_unlocked},
        {FinanceWeb.UserAuth, :require_maintenance_admin}
      ] do
      live "/interna/log", LogLive, :index
    end

    # The ErrorTracker dashboard brings its own layout and live_session.
    error_tracker_dashboard("/interna/errors",
      csp_nonce_assign_key: :csp_nonce,
      on_mount: [
        {FinanceWeb.UserAuth, :require_authenticated},
        {FinanceWeb.UserAuth, :require_unlocked},
        {FinanceWeb.UserAuth, :require_maintenance_admin}
      ]
    )

    live_session :database_maintenance,
      on_mount: [
        {FinanceWeb.UserAuth, :require_authenticated},
        {FinanceWeb.UserAuth, :require_unlocked},
        {FinanceWeb.UserAuth, :require_sudo_mode},
        {FinanceWeb.UserAuth, :require_maintenance_admin}
      ] do
      live "/einstellungen/datenbank", DatabaseLive, :index
    end
  end

  scope "/", FinanceWeb do
    pipe_through [
      :browser,
      :require_authenticated_user,
      :require_unlocked_session,
      :maintenance_admin
    ]

    get "/einstellungen/datenbank/backups/:name", DatabaseBackupController, :download
  end

  # MCP clients authenticate with a personal token, not the browser session.
  scope "/mcp" do
    pipe_through :mcp

    forward "/", Anubis.Server.Transport.StreamableHTTP.Plug, server: FinanceWeb.MCP.Server
  end

  # Other scopes may use custom stacks.
  # scope "/api", FinanceWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:finance_web, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard",
        metrics: FinanceWeb.Telemetry,
        additional_pages: JidoLiveDashboard.pages(),
        csp_nonce_assign_key: :csp_nonce

      forward "/mailbox", Plug.Swoosh.MailboxPreview,
        csp_nonce_assign_key: %{script: :csp_nonce, style: :csp_nonce}
    end
  end

  ## Authentication routes

  scope "/", FinanceWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{FinanceWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", FinanceWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{FinanceWeb.UserAuth, :mount_current_scope}] do
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
