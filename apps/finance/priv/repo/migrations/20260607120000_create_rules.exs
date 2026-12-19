defmodule Finance.Repo.Migrations.CreateRules do
  use Ecto.Migration

  def change do
    create table(:rules) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :group_id, references(:transaction_groups, on_delete: :delete_all), null: false
      add :tags, {:array, :string}, null: false, default: []
      add :conditions, {:array, :map}, null: false, default: []
      add :position, :integer, null: false, default: 0
      add :active, :boolean, null: false, default: true
      timestamps()
    end

    create index(:rules, [:group_id])
    create index(:rules, [:active, :position])
  end
end
