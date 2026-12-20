# Demo data for showing the app without exposing real finances.
#
#   mix run --no-start scripts/demo_data.exs
#   mix run --no-start scripts/demo_data.exs --reset
#   mix run --no-start scripts/demo_data.exs \
#     --db "$HOME/Library/Application Support/finance/finance.db" --reset
#
# Creates a dedicated demo user (never touches your own user) with two accounts,
# 12 months of realistic German bookings, a depot with history, trades and
# capital incomes for the tax page, budgets, savings goals, contracts, rules and
# saved filters.
#
# Deterministic: the same seed produces the same numbers, so screenshots stay
# comparable. Quit the macOS app before seeding its database. The data itself
# is built by Finance.Demo.

{opts, _, invalid} =
  OptionParser.parse(System.argv(),
    strict: [db: :string, email: :string, password: :string, months: :integer, reset: :boolean]
  )

if invalid != [] do
  Mix.raise("Unbekannte Optionen: #{inspect(invalid)}")
end

Logger.configure(level: :warning)

db_path = Path.expand(opts[:db] || "finance_dev.db")

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:phoenix_pubsub)

Application.put_env(
  :finance,
  Finance.Repo,
  :finance
  |> Application.fetch_env!(Finance.Repo)
  |> Keyword.merge(database: db_path, pool_size: 1, journal_mode: :wal, busy_timeout: 5_000)
)

{:ok, _} = Finance.Repo.start_link()
{:ok, _} = Supervisor.start_link([{Phoenix.PubSub, name: Finance.PubSub}], strategy: :one_for_one)

migrations = Application.app_dir(:finance, "priv/repo/migrations")
Ecto.Migrator.run(Finance.Repo, migrations, :up, all: true, log: false)

summary =
  Finance.Demo.seed!(
    Keyword.take(opts, [:email, :password, :months, :reset])
  )

IO.puts("""

Demo-Daten angelegt
  Login:      #{summary.email} / #{summary.password}
  Konten:     2
  Buchungen:  #{summary.bookings}
  Depot:      #{summary.depot} (#{summary.holdings} Positionen)
  Kategorien: #{summary.categories}
  Steuer:     #{summary.trades} Geschäfte, Freistellungsauftrag 1.000 €
  Regeln:     3, Verträge: 3, Sparziele: 3, Filter: 2
""")

IO.puts("Datenbank: #{db_path}")
