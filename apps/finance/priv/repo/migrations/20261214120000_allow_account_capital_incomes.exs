defmodule Finance.Repo.Migrations.AllowAccountCapitalIncomes do
  use Ecto.Migration

  @moduledoc """
  Capital incomes can now come from an account booking (comdirect/FinTS)
  instead of a broker depot. SQLite cannot drop a NOT NULL constraint in
  place, so the table is rebuilt; `depot_id` becomes optional and `account_id`
  is added. Existing depot incomes are copied unchanged.
  """

  @columns """
  id, depot_id, account_id, kind, isin, name, received_on, gross_eur,
  tax_withheld_eur, source, external_id, inserted_at, updated_at
  """

  def up do
    drop index(:capital_incomes, [:depot_id, :source, :external_id])
    drop index(:capital_incomes, [:depot_id, :received_on])

    execute("ALTER TABLE capital_incomes RENAME TO capital_incomes_old")

    create table(:capital_incomes) do
      add :depot_id, references(:depots, on_delete: :delete_all)
      add :account_id, references(:accounts, on_delete: :delete_all)
      add :kind, :string, null: false
      add :isin, :string
      add :name, :string, null: false
      add :received_on, :date, null: false
      add :gross_eur, :decimal, null: false
      # Kapitalertragsteuer, Soli and church tax the bank withheld; NULL means
      # the source did not say.
      add :tax_withheld_eur, :decimal
      add :source, :string, null: false
      add :external_id, :string, null: false

      timestamps()
    end

    execute("""
    INSERT INTO capital_incomes (#{@columns})
    SELECT id, depot_id, NULL, kind, isin, name, received_on, gross_eur,
           tax_withheld_eur, source, external_id, inserted_at, updated_at
    FROM capital_incomes_old
    """)

    execute("DROP TABLE capital_incomes_old")

    create unique_index(:capital_incomes, [:depot_id, :source, :external_id])
    create unique_index(:capital_incomes, [:account_id, :source, :external_id])
    create index(:capital_incomes, [:depot_id, :received_on])
    create index(:capital_incomes, [:account_id, :received_on])
  end

  def down do
    drop index(:capital_incomes, [:account_id, :received_on])
    drop index(:capital_incomes, [:depot_id, :received_on])
    drop index(:capital_incomes, [:account_id, :source, :external_id])
    drop index(:capital_incomes, [:depot_id, :source, :external_id])

    execute("ALTER TABLE capital_incomes RENAME TO capital_incomes_old")

    create table(:capital_incomes) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :isin, :string
      add :name, :string, null: false
      add :received_on, :date, null: false
      add :gross_eur, :decimal, null: false
      add :tax_withheld_eur, :decimal
      add :source, :string, null: false
      add :external_id, :string, null: false

      timestamps()
    end

    # Account-only incomes have no depot and cannot be represented here.
    execute("""
    INSERT INTO capital_incomes
      (id, depot_id, kind, isin, name, received_on, gross_eur,
       tax_withheld_eur, source, external_id, inserted_at, updated_at)
    SELECT id, depot_id, kind, isin, name, received_on, gross_eur,
           tax_withheld_eur, source, external_id, inserted_at, updated_at
    FROM capital_incomes_old
    WHERE depot_id IS NOT NULL
    """)

    execute("DROP TABLE capital_incomes_old")

    create unique_index(:capital_incomes, [:depot_id, :source, :external_id])
    create index(:capital_incomes, [:depot_id, :received_on])
  end
end
