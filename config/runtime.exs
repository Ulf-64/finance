import Config

# Statement PDFs (SPECIFICATION.md §5.8). Must be on a mounted volume in
# production because the database backup does not cover these files. Only set
# when configured; otherwise Finance.Statements.Storage uses its default (and
# tests keep the directory from config/test.exs).
if statements_dir = System.get_env("STATEMENTS_DIR") do
  config :finance, :statements, dir: statements_dir
end

# Bank info database (banks.data) for the FinTS bank list. Without it the
# copy shipped in apps/finance/priv/bankinfo is used.
if bankinfo = System.get_env("FINTS_BANKINFO") do
  config :finance, :fints_bankinfo, bankinfo
end

# Demo mode (DEMO_MODE=true): seeds the demo user on every start, shows its
# login on the log-in page and switches off everything that reaches outside
# (bank connections, payments, MCP, notifications, uploads, quote and logo
# downloads). See Finance.Demo.
demo_mode? = System.get_env("DEMO_MODE") in ["true", "1"]

if demo_mode? do
  config :finance, :demo_mode, true
  config :finance, :price_source, Finance.Demo.Offline
  config :finance, :icon_source, Finance.Demo.Offline
  config :finance, :notifiers, []
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.

if config_env() == :prod do
  # SQLite keeps the whole database in one file. In Docker that file must live
  # on a mounted volume, otherwise every deploy starts from an empty database.
  database_path =
    System.get_env("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      Example: DATABASE_PATH=/data/finance.db
      """

  database_key_file = System.get_env("DATABASE_KEY_FILE")

  backup_keep =
    case Integer.parse(System.get_env("DATABASE_BACKUP_KEEP") || "7") do
      {value, ""} when value > 0 -> value
      _ -> 7
    end

  config :finance, Finance.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5"),
    journal_mode: :wal,
    busy_timeout: 5_000,
    # Opt-in encryption: without DATABASE_KEY_FILE the database stays plain,
    # exactly as before. The key file is created on first boot.
    key_file: database_key_file && Path.expand(database_key_file)

  # Backups live next to the database unless a dedicated path is configured.
  # The path must be on the same mounted volume when running in Docker.
  config :finance, :database_backup,
    path: System.get_env("DATABASE_BACKUP_PATH"),
    keep: backup_keep

  # Log file shown on the Interna page. Defaults to <db dir>/logs so it lives
  # on the mounted volume in Docker. Rotated by size (see Finance.Application).
  config :finance,
         :log_file,
         System.get_env("LOG_FILE") ||
           Path.join([Path.dirname(database_path), "logs", "finance.log"])

  # Only these users may open the database maintenance page. An empty list
  # disables it entirely; local development uses :all (see config/config.exs).
  config :finance_web,
         :maintenance_admin_emails,
         System.get_env("ADMIN_EMAILS", "")
         |> String.split(",", trim: true)
         |> Enum.map(&(&1 |> String.trim() |> String.downcase()))

  # Only the first user may register; set ALLOW_REGISTRATION=true to let
  # more people create accounts on this instance.
  config :finance,
         :allow_registration,
         System.get_env("ALLOW_REGISTRATION") in ["true", "1"]

  # Default lock minutes for users who never saved a preference
  # (see config/config.exs and the settings page).
  session_lock_timeout =
    case Integer.parse(System.get_env("SESSION_LOCK_TIMEOUT_MINUTES") || "15") do
      {value, ""} when value > 0 -> value
      _ -> 15
    end

  config :finance_web, :session_lock_timeout_minutes, session_lock_timeout

  # The secret key base signs and encrypts cookies. SECRET_KEY_BASE wins;
  # without it the secret is generated once and kept next to the database, so
  # a fresh install needs no .env and sessions survive restarts.
  # A throwaway demo needs no stable secret: sessions just end on restart.
  secret_key_base =
    cond do
      secret = System.get_env("SECRET_KEY_BASE") ->
        secret

      demo_mode? ->
        Base.encode64(:crypto.strong_rand_bytes(48))

      true ->
        secret_file = Path.join(Path.dirname(database_path), "secret_key_base")

        with {:error, :enoent} <- File.read(secret_file),
             secret = Base.encode64(:crypto.strong_rand_bytes(48)),
             :ok <- File.write(secret_file, secret),
             :ok <- File.chmod(secret_file, 0o600) do
          secret
        else
          {:ok, secret} ->
            String.trim(secret)

          {:error, reason} ->
            raise """
            SECRET_KEY_BASE is not set and #{secret_file} could not be read or
            created (#{:file.format_error(reason)}). Make the database directory
            writable for the app or set SECRET_KEY_BASE.
            """
        end
    end

  # Host the endpoint is reached under. check_origin (true by default in prod)
  # validates socket origins against this, so it must match how you browse to
  # the app — "localhost" locally, the real hostname (e.g. PHX_HOST=...) in prod.
  host = System.get_env("PHX_HOST") || "localhost"
  port = String.to_integer(System.get_env("PORT") || "4000")

  # Public scheme/port for generated absolute URLs (e.g. email links). Behind a
  # TLS proxy such as `tailscale serve` set PHX_SCHEME=https and
  # PHX_URL_PORT=443; by default URLs point at the HTTP listener itself.
  url_scheme = System.get_env("PHX_SCHEME", "http")
  url_port = String.to_integer(System.get_env("PHX_URL_PORT") || Integer.to_string(port))

  # Bind address. Defaults to all interfaces (the Linux deployment is reached
  # over the network); the macOS .app sets 127.0.0.1 so the UI never leaves the
  # machine.
  bind_ip =
    case System.get_env("FINANCE_BIND_IP", "0.0.0.0") do
      "0.0.0.0" ->
        {0, 0, 0, 0}

      other ->
        case :inet.parse_address(String.to_charlist(other)) do
          {:ok, ip} -> ip
          {:error, _} -> raise "FINANCE_BIND_IP is not an IP address: #{inspect(other)}"
        end
    end

  config :finance_web, FinanceWeb.Endpoint,
    server: true,
    url: [scheme: url_scheme, host: host, port: url_port],
    # Same rule as check_origin: true, plus a log hint naming the right PHX_HOST.
    check_origin: {FinanceWeb.OriginCheck, :allowed?, []},
    http: [
      # Set FINANCE_BIND_IP=127.0.0.1 for a local-only instance.
      ip: bind_ip,
      port: port
    ],
    secret_key_base: secret_key_base

  # ## Using releases
  #
  # If you are doing OTP releases, you need to instruct Phoenix
  # to start each relevant endpoint:
  #
  #     config :finance_web, FinanceWeb.Endpoint, server: true
  #
  # Then you can assemble a release by calling `mix release`.
  # See `mix help release` for more information.

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :finance_web, FinanceWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :finance_web, FinanceWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :finance, Finance.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.
end

# Comdirect API credentials (depot sync). Read from the environment in every
# environment so `mix phx.server` picks them up locally too. Never commit these.
config :finance, :comdirect,
  client_id: System.get_env("COMDIRECT_CLIENT_ID"),
  client_secret: System.get_env("COMDIRECT_CLIENT_SECRET")

# Trade Republic web login (undocumented). Optional overrides for the endpoint
# and the frontend fingerprint; the defaults are compiled into the client.
#
#   TRADE_REPUBLIC_BASE_URL     — defaults to https://api.traderepublic.com
#   TRADE_REPUBLIC_WS_URL       — defaults to wss://api.traderepublic.com
#   TRADE_REPUBLIC_APP_VERSION  — X-TR-App-Version, bump when TR rejects it
#   TRADE_REPUBLIC_USER_AGENT   — browser UA sent on the web login
#   TRADE_REPUBLIC_DUMP_DIR     — debug: write sample timeline details there
config :finance, :trade_republic,
  base_url: System.get_env("TRADE_REPUBLIC_BASE_URL"),
  ws_url: System.get_env("TRADE_REPUBLIC_WS_URL"),
  web_app_version: System.get_env("TRADE_REPUBLIC_APP_VERSION"),
  user_agent: System.get_env("TRADE_REPUBLIC_USER_AGENT"),
  dump_dir: System.get_env("TRADE_REPUBLIC_DUMP_DIR")

# Hanseatic Bank web login (undocumented). The defaults are the public client
# credentials of the "Meine Hanseatic Bank" frontend; the overrides exist for
# when the bank rotates them.
#
#   HANSEATIC_BASE_URL      — defaults to https://connecthb.hanseaticbank.de
#   HANSEATIC_BASIC_AUTH    — Authorization value of the web frontend
#   HANSEATIC_CLIENT_ID     — open-API client id for the SCA status calls
#   HANSEATIC_CLIENT_SECRET — open-API client secret
#   HANSEATIC_USER_AGENT    — browser UA sent on the web login
config :finance, :hanseatic,
  base_url: System.get_env("HANSEATIC_BASE_URL"),
  basic_auth: System.get_env("HANSEATIC_BASIC_AUTH"),
  client_id: System.get_env("HANSEATIC_CLIENT_ID"),
  client_secret: System.get_env("HANSEATIC_CLIENT_SECRET"),
  user_agent: System.get_env("HANSEATIC_USER_AGENT")

# Wise Platform API. The client is not wired into the sync/payment flows; it is
# used from IEx and future jobs. Only set when configured, so tests keep their
# own values (no token, unreachable base URL).
#
#   WISE_API_TOKEN — personal API token (https://wise.com/settings/api-tokens)
#                    or a partner access token
#   WISE_API_URL   — defaults to https://api.wise.com/2026Q4;
#                    sandbox: https://api.wise-sandbox.com/2026Q4
if wise_token = System.get_env("WISE_API_TOKEN") do
  config :finance, :wise, api_token: wise_token
end

if wise_url = System.get_env("WISE_API_URL") do
  config :finance, :wise, base_url: wise_url
end

# Strike API (balance sync, see Finance.Banking.strike_sync/1). Only set when
# configured, so tests keep their own values.
#
#   STRIKE_API_KEY — API key from the Strike dashboard; read scopes
#                    partner.balances.read and partner.rates.ticker suffice
#   STRIKE_API_URL — defaults to https://api.strike.me
if strike_key = System.get_env("STRIKE_API_KEY") do
  config :finance, :strike, api_key: strike_key
end

if strike_url = System.get_env("STRIKE_API_URL") do
  config :finance, :strike, base_url: strike_url
end

# Telegram bot for contract price alerts. Read in every environment so
# `mix phx.server` picks them up locally too. Unset = notifications off.
#
#   TELEGRAM_BOT_TOKEN — from @BotFather
#   TELEGRAM_CHAT_ID   — send your bot a message, then read the chat id from
#                        https://api.telegram.org/bot<TOKEN>/getUpdates
config :finance, :telegram,
  bot_token: System.get_env("TELEGRAM_BOT_TOKEN"),
  chat_id: System.get_env("TELEGRAM_CHAT_ID")

# Enable Banking (PSD2 account information). Read in every environment so
# `mix phx.server` picks them up locally too. Without APP_ID/PRIVATE_KEY the
# client returns `{:error, :not_configured}` and the UI shows a setup hint.
#
#   ENABLE_BANKING_APP_ID             — application id from the control panel
#   ENABLE_BANKING_PRIVATE_KEY        — PEM string (alternative below)
#   ENABLE_BANKING_PRIVATE_KEY_PATH   — path to the PEM file
#   ENABLE_BANKING_BASE_URL           — defaults to https://api.enablebanking.com
#   ENABLE_BANKING_REDIRECT_URL       — must be registered with Enable Banking
config :finance, :enable_banking,
  app_id: System.get_env("ENABLE_BANKING_APP_ID"),
  private_key: System.get_env("ENABLE_BANKING_PRIVATE_KEY"),
  private_key_path: System.get_env("ENABLE_BANKING_PRIVATE_KEY_PATH"),
  base_url: System.get_env("ENABLE_BANKING_BASE_URL"),
  audience: System.get_env("ENABLE_BANKING_AUDIENCE"),
  redirect_url:
    System.get_env("ENABLE_BANKING_REDIRECT_URL") ||
      "http://localhost:4000/banking/callback"

# PSD2 is off unless PSD2_ENABLED is set. Only override when the variable is
# present so the test config can keep the PSD2 paths exercised.
if psd2_enabled = System.get_env("PSD2_ENABLED") do
  config :finance, :psd2_enabled, String.downcase(psd2_enabled) in ["1", "true", "yes", "on"]
end
