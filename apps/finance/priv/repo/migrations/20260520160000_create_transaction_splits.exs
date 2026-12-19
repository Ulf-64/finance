defmodule Finance.Repo.Migrations.CreateTransactionSplits do
  use Ecto.Migration

  @moduledoc """
  Per-transaction category splits. A single bank booking (e.g. a Supermarkt
  receipt that contains groceries + cleaning supplies) can be partitioned
  into N rows, each with its own `group_id` and `amount`. The split sum
  must equal the parent transaction's amount (enforced at the context
  layer, not in SQL).

  Cascade strategy:
    * tx deleted → splits deleted (`:delete_all`)
    * group deleted → splits deleted (`:delete_all`) — keeps the schema
      consistent under NOT NULL group_id; the parent tx is left
      uncategorized as before. Documented edge case: deleting a category
      that has splits will leave the parent transactions un-split. The
      `transactions.group_id` itself is set via the existing FK and uses
      `:nilify_all` from the original migration.
  """

  def change do
    create table(:transaction_splits) do
      add :transaction_id,
          references(:transactions, on_delete: :delete_all),
          null: false

      add :group_id,
          references(:transaction_groups, on_delete: :delete_all),
          null: false

      add :amount, :decimal, precision: 15, scale: 2, null: false

      timestamps()
    end

    create index(:transaction_splits, [:transaction_id])
    create index(:transaction_splits, [:group_id])
  end
end
