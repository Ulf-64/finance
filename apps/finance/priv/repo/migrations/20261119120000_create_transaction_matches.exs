defmodule Finance.Repo.Migrations.CreateTransactionMatches do
  use Ecto.Migration

  @moduledoc """
  Stores the user's decision about a pair of bookings that might be a
  duplicate or a refund of one another.

  Candidates are derived from the bookings on every visit; only the decision
  is persisted. `dismissed` rows keep a rejected pair from being proposed
  again, `confirmed` rows are the actual assignment the user made.

  The pair is stored in ascending id order by the context, so a decision
  cannot exist twice in reversed order.
  """

  def change do
    create table(:transaction_matches) do
      add :kind, :string, null: false
      add :status, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :transaction_id, references(:transactions, on_delete: :delete_all), null: false
      add :matched_transaction_id, references(:transactions, on_delete: :delete_all), null: false

      timestamps()
    end

    create unique_index(:transaction_matches, [:transaction_id, :matched_transaction_id])
    create index(:transaction_matches, [:user_id])
    create index(:transaction_matches, [:matched_transaction_id])
  end
end
