defmodule Finance.Repo.Migrations.AddFundYearPrices do
  use Ecto.Migration

  def change do
    create table(:fund_year_prices) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :isin, :string, null: false
      add :year, :integer, null: false
      add :price_eur, :decimal, null: false
      add :source, :string, null: false

      timestamps()
    end

    create unique_index(:fund_year_prices, [:user_id, :isin, :year])
  end
end
