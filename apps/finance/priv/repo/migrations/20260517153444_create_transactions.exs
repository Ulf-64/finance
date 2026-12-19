defmodule Finance.Repo.Migrations.CreateTransactions do
  use Ecto.Migration

  def change do
    create table(:transactions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :booking_date, :date
      add :value_date, :date
      add :status, :string
      add :payer, :string
      add :payee, :string
      add :purpose, :text
      add :transaction_type, :string
      add :iban, :string
      add :amount, :decimal, precision: 15, scale: 2
      add :creditor_id, :string
      add :mandate_reference, :string
      add :customer_reference, :string

      timestamps()
    end
  end
end
