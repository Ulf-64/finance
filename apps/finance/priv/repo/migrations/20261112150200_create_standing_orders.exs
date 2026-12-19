defmodule Finance.Repo.Migrations.CreateStandingOrders do
  use Ecto.Migration

  def change do
    create table(:standing_orders) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :nilify_all)

      add :payment_type, :string, null: false, default: "SEPA"
      add :creditor_name, :string, null: false
      add :creditor_iban, :string, null: false
      add :creditor_bic, :string
      add :amount, :decimal, precision: 15, scale: 2, null: false
      add :currency, :string, null: false, default: "EUR"
      add :remittance, :text
      add :end_to_end_id, :string

      add :interval, :string, null: false, default: "monthly"
      add :next_due_on, :date, null: false
      # First due date of the schedule; every occurrence is computed from it
      # so month-end dates do not drift (31.01. -> 28.02. -> 31.03.).
      add :anchor_on, :date, null: false
      add :end_on, :date
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create index(:standing_orders, [:user_id])
    create index(:standing_orders, [:user_id, :next_due_on])
  end
end
