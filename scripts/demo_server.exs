# Starts the app against a separate demo database, e.g. for screenshots.
#
#   mix run --no-start scripts/demo_data.exs --db /tmp/finance_demo.db --reset
#   PORT=4100 mix run --no-start scripts/demo_server.exs /tmp/finance_demo.db
#
# config/dev.exs fixes the database file and DATABASE_PATH is only read in
# prod, so the repo is pointed at the given file before the apps start.
# Stop it with Ctrl-C twice or `pkill -f demo_server.exs`.

db =
  case System.argv() do
    [path] -> Path.expand(path)
    _ -> Mix.raise("Usage: mix run --no-start scripts/demo_server.exs <database file>")
  end

unless File.exists?(db), do: Mix.raise("#{db} not found: seed it with scripts/demo_data.exs first")

Application.put_env(:phoenix, :serve_endpoints, true, persistent: true)
Application.load(:finance)

Application.put_env(
  :finance,
  Finance.Repo,
  Keyword.put(Application.fetch_env!(:finance, Finance.Repo), :database, db)
)

{:ok, _} = Application.ensure_all_started(:finance_web)
IO.puts("Demo server ready with #{db}")
Process.sleep(:infinity)
