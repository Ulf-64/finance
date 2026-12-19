defmodule Finance.Repo.Migrations.CreateCapitalIncomes do
  use Ecto.Migration

  @moduledoc """
  Interest, dividends and fund distributions per depot, imported from the
  brokers. They use up the Sparer-Pauschbetrag like realized gains.

  The depot is the one whose bank pays the income, so its Freistellungsauftrag
  applies. `[depot_id, source, external_id]` is unique so a re-sync is
  idempotent.
  """

  def change do
    create table(:capital_incomes) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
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

    create unique_index(:capital_incomes, [:depot_id, :source, :external_id])
    create index(:capital_incomes, [:depot_id, :received_on])
  end
end
