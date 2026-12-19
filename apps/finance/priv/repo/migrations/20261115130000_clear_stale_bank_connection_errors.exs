defmodule Finance.Repo.Migrations.ClearStaleBankConnectionErrors do
  use Ecto.Migration

  # Before the scheduler was limited to the PSD2 provider, active Comdirect,
  # Trade Republic and Hanseatic connections were also synced through Enable
  # Banking. The resulting 422 responses were stored in `last_error` and shown
  # as a raw inspect dump on the accounts page. Those providers report errors
  # in their own interactive flows, so the stale value can be dropped.
  def up do
    execute("UPDATE bank_connections SET last_error = NULL WHERE provider <> 'enable_banking'")
  end

  def down, do: :ok
end
