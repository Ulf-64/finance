defmodule Finance.Repo.Migrations.CreateDepots do
  use Ecto.Migration

  def change do
    create table(:depots) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :bank, :string
      timestamps()
    end

    create table(:holdings) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :isin, :string
      add :symbol, :string
      add :type, :string, null: false, default: "Aktie"
      add :quantity, :decimal, precision: 18, scale: 6, null: false, default: 0
      add :purchase_price, :decimal, precision: 15, scale: 4
      add :currency, :string, null: false, default: "EUR"
      add :current_price, :decimal, precision: 15, scale: 4
      add :price_updated_at, :utc_datetime
      timestamps()
    end

    create index(:holdings, [:depot_id])
  end
end
