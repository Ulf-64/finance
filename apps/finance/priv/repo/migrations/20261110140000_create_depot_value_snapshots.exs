defmodule Finance.Repo.Migrations.CreateDepotValueSnapshots do
  use Ecto.Migration

  def change do
    create table(:depot_value_snapshots) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
      add :date, :date, null: false
      add :value_eur, :decimal, precision: 15, scale: 2, null: false

      timestamps()
    end

    create unique_index(:depot_value_snapshots, [:depot_id, :date])
  end
end
