# This file is responsible for configuring your umbrella
# and **all applications** and their dependencies with the
# help of the Config module.
#
# Note that all applications in your umbrella share the
# same configuration and dependencies, which is why they
# all use the same configuration file. If you want different
# configurations or dependencies per app, it is best to
# move said applications out of the umbrella.
import Config

# Custom MIME types for bank import files (LiveView upload validation).
config :mime, :types, %{
  "application/x-qif" => ["qif"],
  "application/x-ofx" => ["ofx", "qfx"],
  "application/vnd.mt940" => ["sta", "mt940", "940"],
  "application/x-plist" => ["plist"],
  "application/vnd.sqlite3" => ["sqlite", "sqlite3", "db"]
}

config :finance, :scopes,
  user: [
    default: true,
    module: Finance.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Finance.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

# Configure Mix tasks and generators
config :finance,
  ecto_repos: [Finance.Repo]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :finance, Finance.Mailer, adapter: Swoosh.Adapters.Local

# tzdata is pulled in transitively (via jido) and we don't use its auto-update.
# Disabling it stops the release_updater from polling and writing into its priv
# dir — which fails when the release runs from a read-only .app/DMG.
config :tzdata, :autoupdate, :disabled

# Source for securities quotes (depot feature). Swapped to a stub in tests.
config :finance, :price_source, Finance.Depots.YahooClient

# Brokerage source for syncing real depots (Comdirect). Swapped to a stub in
# tests. Credentials are read from `config :finance, :comdirect` (see runtime.exs).
config :finance, :brokerage_source, Finance.Depots.ComdirectClient

# Trade Republic depot sync (undocumented web login). Swapped to a stub in
# tests; optional endpoint overrides are read from `config :finance, :trade_republic`.
config :finance, :trade_republic_source, Finance.Depots.TradeRepublicClient

# Hanseatic Bank account sync (undocumented web login). Swapped to a stub in
# tests; optional endpoint overrides are read from `config :finance, :hanseatic`.
config :finance, :hanseatic_source, Finance.Banking.HanseaticClient

# PSD2 account-information provider. Swapped to a stub in tests.
# Credentials are read from `config :finance, :enable_banking` (see runtime.exs).
config :finance, :banking_source, Finance.Banking.EnableBanking

# PSD2 payment-initiation provider (credit transfers only). Swapped to a stub
# in tests so no test can move real money.
config :finance, :payment_source, Finance.Banking.EnableBanking

# PSD2 (Enable Banking) is opt-in and off by default. Disabled means: no PSD2
# option in the setup wizard, no scheduled PSD2 syncs and no PSD2 payments.
# Set PSD2_ENABLED=true to offer the integration again (see runtime.exs).
config :finance, :psd2_enabled, false

# Statement PDF archive and retrieval (SPECIFICATION.md §8.6). The directory
# is empty here; `Finance.Statements.Storage` falls back to
# `~/.finance/statements`. Retrieval runs over FinTS; swapped to a stub in
# tests.
config :finance, :statements, dir: nil
config :finance, :statements_source, Finance.Statements.FinTS

# Background jobs (bank sync, consent reminders). Oban's own tables are created
# by the AddObanJobsTable migration.
config :finance, Oban,
  repo: Finance.Repo,
  # SQLite has no LISTEN/NOTIFY and no advisory locks. The Lite engine polls
  # and uses ordinary row locking instead; Oban then swaps in a matching
  # notifier/peer on its own.
  engine: Oban.Engines.Lite,
  queues: [default: 10, banking: 5],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    {Oban.Plugins.Cron,
     crontab: [
       # Keep balances + transactions within typical bank rate limits.
       # The UI's "sync now" is always available on top of this.
       {"0 */12 * * *", Finance.Banking.ScheduleSyncsWorker},
       # Strike balances (BTC valued in EUR); no-op without STRIKE_API_KEY.
       {"15 * * * *", Finance.Banking.StrikeSyncWorker},
       # Due statement retrievals; retries daily while no new PDF exists.
       {"0 7 * * *", Finance.Statements.ScheduleWorker},
       {"0 8 * * *", Finance.Banking.ConsentWorker},
       # Cancellation deadline reminders; a deadline approaches without imports.
       {"30 8 * * *", Finance.Contracts.DeadlineWorker},
       # Year-end fund prices for the Vorabpauschale; only missing ones are fetched.
       {"45 6 * * *", Finance.Tax.FundPriceWorker},
       # Payment statuses only settle after the customer approved at the bank.
       {"*/10 * * * *", Finance.Payments.RefreshWorker},
       # Due standing orders become drafts in the outbox.
       {"0 6 * * *", Finance.Payments.StandingOrderWorker},
       # Encrypted (or plain) database snapshot; keeps the newest backups.
       {"0 3 * * *", Finance.Database.BackupWorker}
     ]}
  ]

# Push notifications (contract price alerts).
# Bot token and chat id come from `config :finance, :telegram` (see
# runtime.exs); without them Telegram is a no-op. The macOS notifier only
# fires inside the local bundle, where `osascript` exists. Tests swap the
# whole fan-out for a stub.
config :finance, :notifier, Finance.Notifier.Multi
config :finance, :notifiers, [Finance.Notifier.Telegram, Finance.Notifier.MacOS]

# Merchant logo downloads. Only ever called with URLs from
# `Finance.Merchants.Catalog` — never with anything derived from booking text.
config :finance, :icon_source, Finance.Merchants.HttpIconSource

# Generous safety net for long-running Jido actions.
config :jido_action, default_timeout: 120_000

config :finance_web,
  ecto_repos: [Finance.Repo],
  generators: [context_app: :finance]

# Database maintenance is a global, destructive surface. In development and
# test every authenticated user may open it; production narrows this down via
# ADMIN_EMAILS in config/runtime.exs.
config :finance_web, :maintenance_admin_emails, :all

# Registration stays open in dev/test. In production only the first user may
# register unless ALLOW_REGISTRATION=true (see config/runtime.exs).
config :finance, :allow_registration, true

# Automatic screen lock for authenticated sessions. The browser hook locks the
# UI after this many minutes without activity, and after the tab stayed hidden
# (minimized window, screen saver, system lock). Production can override this
# via SESSION_LOCK_TIMEOUT_MINUTES.
config :finance_web, :session_lock_timeout_minutes, 15

# Configures the endpoint
config :finance_web, FinanceWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: FinanceWeb.ErrorHTML, json: FinanceWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Finance.PubSub,
  live_view: [signing_salt: "mRNhY9eE"]

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  finance_web: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../apps/finance_web/assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.7",
  finance_web: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("../apps/finance_web", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Request and LiveView event parameters are logged; mask every credential.
# Keys match by substring: "password" also covers "password_confirmation",
# the rest are the broker login fields (phone, PIN, Zugangsnummer, TAN and
# the Trade Republic authenticator code).
config :phoenix, :filter_parameters, ["password", "pin", "phone", "zugangsnummer", "tan", "code"]

# ErrorTracker records exceptions in the app database (Interna → Error Tracker).
# otp_app decides which stacktrace line counts as the error's source; the
# domain code in :finance is where most bugs originate.
config :error_tracker,
  repo: Finance.Repo,
  otp_app: :finance,
  filter: FinanceWeb.ErrorTrackerFilter

# ErrorHealer turns new ErrorTracker occurrences into GitLab diagnosis issues
# (plus a Telegram message). It only starts when GITLAB_TOKEN and
# GITLAB_PROJECT_ID are set (see Finance.Application).
config :error_healer,
  repo: Finance.Repo,
  pubsub: Finance.PubSub,
  jido: Finance.Jido,
  source_app_dirs: ["apps/finance", "apps/finance_web"],
  gitlab: [
    token: {:system, "GITLAB_TOKEN"},
    project_id: {:system, "GITLAB_PROJECT_ID"}
  ],
  telegram: [
    bot_token: {:system, "TELEGRAM_BOT_TOKEN"},
    chat_id: {:system, "TELEGRAM_CHAT_ID"}
  ]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
