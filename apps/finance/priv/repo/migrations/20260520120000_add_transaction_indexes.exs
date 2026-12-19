defmodule Finance.Repo.Migrations.AddTransactionIndexes do
  use Ecto.Migration

  @moduledoc """
  Two new indexes on `transactions`:

  1. Composite `(booking_date, group_id)` — speeds up the date-range
     filters used by `list_transactions/1` and `expenses_by_group/2`.
     Without this every listing scans the table.

  2. Composite unique on the six "natural-key" columns of a bank booking,
     wrapped in COALESCE so NULLs are treated as equal across re-imports.
     Prevents duplicate inserts when the user re-imports an overlapping CSV
     (DKB monthly exports overlap by design).

     Implemented as an expression index because `NULLS NOT DISTINCT` (PG 15+)
     would lock out PG 14 users. The COALESCE sentinels (1900-01-01 for
     value_date, '' for payer/payee/purpose) work on every PG version.

     The corresponding `ON CONFLICT` target in `CsvImporter` must mirror
     this exact expression list.

     SQLite stores :date as TEXT (ISO-8601), so the sentinel is a plain
     string literal — `'1900-01-01'::date` is PostgreSQL-only syntax.
  """

  def change do
    create index(:transactions, [:booking_date, :group_id])

    execute(
      """
      CREATE UNIQUE INDEX transactions_dedup_idx
      ON transactions (
        booking_date,
        COALESCE(value_date, '1900-01-01'),
        amount,
        COALESCE(payer, ''),
        COALESCE(payee, ''),
        COALESCE(purpose, '')
      )
      """,
      "DROP INDEX transactions_dedup_idx"
    )
  end
end
