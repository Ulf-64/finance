defmodule Finance.Repo.Migrations.ExtendAccountsForBanking do
  use Ecto.Migration

  def up do
    alter table(:accounts) do
      add :bank_connection_id, references(:bank_connections, on_delete: :nilify_all)
      add :external_id, :string
      add :type, :string
      add :currency, :string, default: "EUR"
      add :available_balance, :decimal, precision: 15, scale: 2
      add :balance_updated_at, :utc_datetime
    end

    # Provider accounts (e.g. credit cards) do not always expose an IBAN.
    # The column is nullable from the start (see CreateAccounts) — SQLite cannot
    # drop a NOT NULL constraint without rebuilding the table.

    drop unique_index(:accounts, [:user_id, :iban])
    create unique_index(:accounts, [:user_id, :iban], where: "iban IS NOT NULL")

    create index(:accounts, [:bank_connection_id])

    create unique_index(:accounts, [:bank_connection_id, :external_id],
             where: "external_id IS NOT NULL",
             name: :accounts_bank_connection_external_index
           )
  end

  def down do
    drop unique_index(:accounts, [:bank_connection_id, :external_id],
           name: :accounts_bank_connection_external_index
         )

    drop index(:accounts, [:bank_connection_id])

    drop unique_index(:accounts, [:user_id, :iban], where: "iban IS NOT NULL")
    create unique_index(:accounts, [:user_id, :iban])

    alter table(:accounts) do
      remove :balance_updated_at
      remove :available_balance
      remove :currency
      remove :type
      remove :external_id
      remove :bank_connection_id
    end
  end
end
