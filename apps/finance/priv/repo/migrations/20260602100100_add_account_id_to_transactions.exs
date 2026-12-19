defmodule Finance.Repo.Migrations.AddAccountIdToTransactions do
  use Ecto.Migration

  def change do
    alter table(:transactions) do
      # Nullable: existing transactions stay un-attributed until the user
      # backfills them. `on_delete: :restrict` so deleting an account with
      # bookings attached forces the user to reassign or remove them first.
      add :account_id, references(:accounts, on_delete: :restrict)
    end

    create index(:transactions, [:account_id])
  end
end
