defmodule Finance.Repo.Migrations.AddMerchantAssignments do
  use Ecto.Migration

  def change do
    # "Bookings matching <expression> belong to merchant <name>", for bookings
    # whose counterparty is not the merchant (e.g. girocard payments the bank
    # collects in its own name). See Finance.Merchants.Assignments.
    create table(:merchant_assignments) do
      add :expression, :string, null: false
      add :name, :string, null: false

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create index(:merchant_assignments, [:user_id])

    # The merchant name an assignment gave the booking; nil uses the
    # counterparty.
    alter table(:transactions) do
      add :merchant, :string
    end
  end
end
