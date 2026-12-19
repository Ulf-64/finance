defmodule Finance.Repo.Migrations.CreateSavedFilters do
  use Ecto.Migration

  def change do
    create table(:saved_filters) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :params, :map, null: false, default: %{}

      timestamps()
    end

    create index(:saved_filters, [:user_id])
    create unique_index(:saved_filters, [:user_id, :name])
  end
end
