defmodule Finance.Repo.Migrations.RebalanceUserScopedIndexes do
  use Ecto.Migration

  # `user_id` is part of every root table from the start (see the create-table
  # migrations). What remains here is the index work that used to accompany the
  # backfill: a lookup index per owner column, and swapping the globally unique
  # indexes for per-user composites.
  #
  # The original version of this migration added the column and backfilled it.
  # That needed `ALTER COLUMN ... SET NOT NULL`, which SQLite cannot express
  # without rebuilding the table — so the column now ships in the CREATE TABLE
  # and this migration only touches indexes.

  @tables ~w(
    transactions
    transaction_groups
    accounts
    depots
    rules
    savings_goals
    dismissed_subscriptions
    classifier_corrections
  )

  def up do
    for table <- @tables do
      create index(table, [:user_id])
    end

    # Swap globally-unique indexes for per-user composite ones.
    drop unique_index(:transaction_groups, [:name])
    create unique_index(:transaction_groups, [:user_id, :name])

    drop unique_index(:accounts, [:iban])
    create unique_index(:accounts, [:user_id, :iban])

    drop unique_index(:savings_goals, [:name])
    create unique_index(:savings_goals, [:user_id, :name])

    drop unique_index(:dismissed_subscriptions, [:counterparty])
    create unique_index(:dismissed_subscriptions, [:user_id, :counterparty])

    drop unique_index(:classifier_corrections, [:text])
    create unique_index(:classifier_corrections, [:user_id, :text])

    # Comdirect sync upserts by external_id — keep it unique per user.
    create unique_index(:depots, [:user_id, :external_id], where: "external_id IS NOT NULL")
  end

  def down do
    drop unique_index(:depots, [:user_id, :external_id])

    drop unique_index(:classifier_corrections, [:user_id, :text])
    create unique_index(:classifier_corrections, [:text])

    drop unique_index(:dismissed_subscriptions, [:user_id, :counterparty])
    create unique_index(:dismissed_subscriptions, [:counterparty])

    drop unique_index(:savings_goals, [:user_id, :name])
    create unique_index(:savings_goals, [:name])

    drop unique_index(:accounts, [:user_id, :iban])
    create unique_index(:accounts, [:iban])

    drop unique_index(:transaction_groups, [:user_id, :name])
    create unique_index(:transaction_groups, [:name])

    for table <- @tables do
      drop index(table, [:user_id])
    end
  end
end
