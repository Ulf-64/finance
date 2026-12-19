defmodule Finance.Repo.Migrations.ScopeTransactionsDedupIndexByUser do
  use Ecto.Migration

  @moduledoc """
  The original dedup index was global. With multiple users, two identical
  bookings from different users would collide and one would be silently
  dropped. Scope the natural key by `user_id` so dedup stays per-user.

  SQLite stores :date as TEXT, so the sentinel is `'1900-01-01'` without the
  PostgreSQL `::date` cast.
  """

  def up do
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
  end

  def down do
    execute("DROP INDEX IF EXISTS transactions_dedup_idx")

    execute("""
    CREATE UNIQUE INDEX transactions_dedup_idx
    ON transactions (
      booking_date,
      COALESCE(value_date, '1900-01-01'),
      amount,
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    """)
  end
end
