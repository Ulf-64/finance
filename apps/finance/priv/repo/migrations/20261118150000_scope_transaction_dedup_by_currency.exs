defmodule Finance.Repo.Migrations.ScopeTransactionDedupByCurrency do
  use Ecto.Migration

  @moduledoc """
  Amounts are values with a currency (SPECIFICATION.md §6.11), so two bookings
  that agree in date, amount and text but differ in currency are not
  duplicates. Add the currency to the natural key.

  The index stays partial (`WHERE splitted <> 2`) so split parts with equal
  amounts can coexist.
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
    WHERE splitted <> 2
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
      COALESCE(payer, ''),
      COALESCE(payee, ''),
      COALESCE(purpose, '')
    )
    WHERE splitted <> 2
    """)
  end
end
