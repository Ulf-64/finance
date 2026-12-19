defmodule Finance.Repo.Migrations.AddSplittingToTransactions do
  use Ecto.Migration

  @moduledoc """
  Replaces the old `transaction_splits` allocation table with MoneyMoney's
  split model (SPECIFICATION.md §8.5): a booking is split into real
  transaction rows.

    * `splitted` — `0` normal booking, `1` split parent (bracket only, never
      counted in balances or sums), `2` split part.
    * `split_key` — the parent's id for a part; the booking's own id for a
      parent. Regular bookings leave it NULL and sort by their own id.

  The unique dedup index no longer covers parts, otherwise two parts with the
  same amount, counterparty and purpose (a 50/50 split) would collide.
  Parents keep participating so a re-import still dedupes against the
  original booking.
  """

  def up do
    alter table(:transactions) do
      add :splitted, :integer, null: false, default: 0
      add :split_key, :integer
    end

    create index(:transactions, [:split_key])

    execute("DROP INDEX IF EXISTS transactions_dedup_idx")

    execute("""
    CREATE UNIQUE INDEX transactions_dedup_idx
    ON transactions (
      user_id,
      booking_date,
      COALESCE(value_date, '1900-01-01'),
      amount,
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    WHERE splitted <> 2
    """)

    drop table(:transaction_splits)
  end

  def down do
    execute("DROP INDEX IF EXISTS transactions_dedup_idx")

    execute("""
    CREATE UNIQUE INDEX transactions_dedup_idx
    ON transactions (
      user_id,
      booking_date,
      COALESCE(value_date, '1900-01-01'),
      amount,
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    """)

    drop index(:transactions, [:split_key])

    alter table(:transactions) do
      remove :splitted
      remove :split_key
    end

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
