defmodule Finance.Repo.Migrations.AddFirstSeenPositions do
  use Ecto.Migration

  def up do
    create table(:first_seen_positions) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
      add :isin, :string, null: false
      add :first_seen_on, :date, null: false

      timestamps()
    end

    create unique_index(:first_seen_positions, [:depot_id, :isin])

    # Positions held today were seen at the latest when their depot was
    # created; the real date is unknown.
    execute("""
    INSERT INTO first_seen_positions (depot_id, isin, first_seen_on, inserted_at, updated_at)
    SELECT DISTINCT h.depot_id, h.isin, date(d.inserted_at), datetime('now'), datetime('now')
    FROM holdings h JOIN depots d ON d.id = h.depot_id
    WHERE h.isin IS NOT NULL
    """)
  end

  def down do
    drop table(:first_seen_positions)
  end
end
