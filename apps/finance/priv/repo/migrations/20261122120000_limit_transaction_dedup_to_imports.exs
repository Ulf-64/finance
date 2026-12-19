defmodule Finance.Repo.Migrations.LimitTransactionDedupToImports do
  use Ecto.Migration

  @moduledoc """
  The natural-key dedup index protects manual and CSV imports from being
  inserted twice. Bank imports carry their own `external_id` and must be
  allowed to store two genuinely identical bookings, for example two equal
  instant transfers on the same day. Restrict the index to rows without an
  `external_id`.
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
      COALESCE(currency, 'EUR'),
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    WHERE splitted <> 2 AND external_id IS NULL
    """)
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
      COALESCE(currency, 'EUR'),
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    WHERE splitted <> 2
    """)
  end
end
