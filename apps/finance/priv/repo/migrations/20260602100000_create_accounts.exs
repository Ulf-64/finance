defmodule Finance.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:accounts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      # Nullable: provider accounts (e.g. credit cards) do not always expose an
      # IBAN. Uniqueness is enforced by a partial index in
      # ExtendAccountsForBanking.
      add :iban, :string
      add :bank, :string
      add :opening_balance, :decimal, precision: 14, scale: 2, default: 0

      timestamps()
    end

    create unique_index(:accounts, [:iban])
  end
end
