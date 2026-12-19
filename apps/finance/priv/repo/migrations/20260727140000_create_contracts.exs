defmodule Finance.Repo.Migrations.CreateContracts do
  use Ecto.Migration

  def change do
    create table(:contracts) do
      add :name, :string, null: false
      # Derived from the first assigned booking; drives the suggestion list.
      # Nullable because a contract can be curated purely by hand.
      add :counterparty, :string

      # Analysis result, written by the Jido agent. `last_analyzed_at` NULL
      # means "needs analysis" — that's the queue the agent works off.
      add :last_analyzed_at, :utc_datetime
      add :cadence, :string
      add :occurrences, :integer
      add :latest_amount, :decimal, precision: 15, scale: 2
      add :previous_amount, :decimal, precision: 15, scale: 2
      add :latest_delta_pct, :float
      add :trend, :string

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create index(:contracts, [:user_id])
    create unique_index(:contracts, [:user_id, :name])
    create index(:contracts, [:user_id, :last_analyzed_at])

    create table(:contract_transactions) do
      add :contract_id, references(:contracts, on_delete: :delete_all), null: false
      add :transaction_id, references(:transactions, on_delete: :delete_all), null: false

      timestamps(updated_at: false)
    end

    create unique_index(:contract_transactions, [:contract_id, :transaction_id])
    create index(:contract_transactions, [:transaction_id])
  end
end
