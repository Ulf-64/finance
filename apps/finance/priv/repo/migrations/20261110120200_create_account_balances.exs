defmodule Finance.Repo.Migrations.CreateAccountBalances do
  use Ecto.Migration

  def change do
    create table(:account_balances) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :balance, :decimal, precision: 15, scale: 2
      add :available_balance, :decimal, precision: 15, scale: 2
      add :currency, :string
      add :captured_at, :utc_datetime, null: false

      timestamps()
    end

    create index(:account_balances, [:account_id])
    create unique_index(:account_balances, [:account_id, :captured_at])
  end
end
