defmodule Finance.Repo.Migrations.AddCurrencyValues do
  use Ecto.Migration

  @moduledoc """
  Currency as a value, not a bare number (SPECIFICATION.md §6.11).

  * `transactions` gains the foreign-currency side of a booking: charges
    (`CHGS`), the compensation amount (`COAM`), the EUR original amount
    (`OAMT`) and their currencies. `original_amount`/`original_currency`
    stay the original-currency amount (`OCMT`) and `exchange_rate` the rate
    (`EXCH`).
  * `transaction_groups` (categories) and `category_groups` carry a currency,
    so budgets and category reports are formed in the category's currency.
    EUR is the default; existing rows keep their meaning.
  """

  def up do
    alter table(:transactions) do
      add :charges, :decimal, precision: 15, scale: 2
      add :charges_currency, :string
      add :compensation_amount, :decimal, precision: 15, scale: 2
      add :compensation_currency, :string
      add :original_eur_amount, :decimal, precision: 15, scale: 2
    end

    alter table(:transaction_groups) do
      add :currency, :string, null: false, default: "EUR"
    end

    alter table(:category_groups) do
      add :currency, :string, null: false, default: "EUR"
    end

    create index(:transactions, [:user_id, :currency])
  end

  def down do
    drop index(:transactions, [:user_id, :currency])

    alter table(:category_groups) do
      remove :currency
    end

    alter table(:transaction_groups) do
      remove :currency
    end

    alter table(:transactions) do
      remove :original_eur_amount
      remove :compensation_currency
      remove :compensation_amount
      remove :charges_currency
      remove :charges
    end
  end
end
