import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :pbkdf2_elixir, :rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :finance, Finance.Repo,
  database: Path.expand("../finance_test#{System.get_env("MIX_TEST_PARTITION")}.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox,
  # SQLite allows only one writer at a time, so the sandbox cannot run tests
  # in parallel. `async: true` on a data test would deadlock, not just slow
  # things down — see the note in Finance.DataCase. One pooled connection also
  # keeps a new test from racing a connection that is still closing after a
  # LiveView process died mid-query ("Database busy").
  pool_size: 1,
  journal_mode: :wal,
  busy_timeout: 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :finance_web, FinanceWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "t0LHRlKxiCRDuG4mMcp5ejp2nWuglJHRMXbc5bSzuf8e1NmRa3J1zBmM/NrKGVGx",
  server: false

# Errors raised on purpose in tests must not end up in the tracker, and the
# healer must never start (no GitLab/Telegram calls).
config :error_tracker, enabled: false
config :error_healer, gitlab: []

# Print only warnings and errors during test
config :logger, level: :warning

# In test we don't send emails
config :finance, Finance.Mailer, adapter: Swoosh.Adapters.Test

# Deterministic price source in tests — no network calls.
config :finance, :price_source, Finance.Depots.PriceSourceStub

# Deterministic brokerage source in tests — no network, no real credentials.
config :finance, :brokerage_source, Finance.Depots.BrokerageSourceStub

# Deterministic Trade Republic source in tests — no network, no real login.
config :finance, :trade_republic_source, Finance.Depots.TradeRepublicStub

# Deterministic Hanseatic Bank source in tests — no network, no real login.
config :finance, :hanseatic_source, Finance.Banking.HanseaticStub

# Deterministic banking source in tests — no network, no real consent.
config :finance, :banking_source, Finance.Banking.Stub

# Deterministic payment source in tests — no network, no real money.
config :finance, :payment_source, Finance.Banking.Stub

# PSD2 is off in production by default. Tests keep it on so the PSD2 paths
# stay covered; tests for the disabled state switch it off explicitly.
config :finance, :psd2_enabled, true

# Statements are written below the repository's ignored tmp directory; the
# retrieval source never touches a real bank in tests.
config :finance, :statements, dir: Path.expand("../tmp/statements", __DIR__)
config :finance, :statements_source, Finance.Statements.SourceStub

# The native FinTS client never talks to a real bank in tests; tests that need
# bank responses stub the transport explicitly.
config :fints, :transport, FinTS.DisabledTransport

# The native client requires a registered product id.
config :finance, :fints, product_id: "finance"

# Small excerpt of the bank info database instead of the installed one.
config :finance,
       :fints_bankinfo,
       Path.expand("../apps/finance/test/support/bankinfo/banks.data", __DIR__)

# Oban must not run jobs during tests; each test drives the worker directly
# or asserts on enqueued jobs.
config :finance, Oban, testing: :manual, queues: false, plugins: false

# Never write test backups into the repository.
config :finance, :database_backup,
  path: Path.expand("../tmp/database_backups", __DIR__),
  keep: 2

# No network, no bot token — the stub forwards messages to subscribed test
# processes so tests can assert on what would have been sent.
config :finance, :notifier, Finance.NotifierStub

# No network for merchant logos either; the stub covers each failure mode.
config :finance, :icon_source, Finance.Merchants.IconSourceStub

# Don't trigger the async classification agent from the importer in tests.
# Classification is exercised directly via ClassifyPending.run/2 in dedicated
# tests, where the DB sandbox is owned by the test process.
config :finance, :auto_classify_on_import, false

# Same reasoning for the contract analysis agent — `Finance.ContractsAgentTest`
# re-enables it for the one test that exercises the Jido round-trip.
config :finance, :auto_analyze_contracts, false

# And for the notification agent — `Finance.NotificationsAgentTest` re-enables
# it for the Jido round-trip; every other test calls `run_checks/2` directly.
config :finance, :auto_notify, false

# Don't seed default labels in tests — each test sets up its own fixtures
# and the seed write happens outside the SQL sandbox transaction.
config :finance, :seed_default_labels, false

# The Wise client never talks to the real API in tests: no token and an
# unreachable base URL. Tests that exercise it start Bypass and override both.
config :finance, :wise, api_token: nil, base_url: "https://wise.invalid/2026Q4"

# Same for the Strike client.
config :finance, :strike, api_key: nil, base_url: "https://strike.invalid"

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true
