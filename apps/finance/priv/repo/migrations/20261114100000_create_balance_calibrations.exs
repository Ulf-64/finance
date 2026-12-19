defmodule Finance.Repo.Migrations.CreateBalanceCalibrations do
  use Ecto.Migration

  def change do
    # Manual support points for the balance curve: the balance of an account
    # at the end of a given day, entered by the user to correct the curve.
    create table(:balance_calibrations) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :date, :date, null: false
      add :balance, :decimal, precision: 15, scale: 2, null: false

      timestamps()
    end

    create index(:balance_calibrations, [:user_id])
    create unique_index(:balance_calibrations, [:account_id, :date])
  end
end
