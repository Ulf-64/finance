defmodule Finance.Repo.Migrations.CreateMerchantNames do
  use Ecto.Migration

  def change do
    # A user-chosen display name per merchant key (see FinanceWeb.MerchantIcon.key/1).
    # Without a row the name is derived from the bookings.
    create table(:merchant_names) do
      add :merchant_key, :string, null: false
      add :name, :string, null: false

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create unique_index(:merchant_names, [:user_id, :merchant_key])
  end
end
