defmodule Finance.Repo.Migrations.AddExternalIdToDepots do
  use Ecto.Migration

  def change do
    alter table(:depots) do
      # Identifier from an external provider (e.g. the Comdirect depotId) used
      # to find and replace the depot's holdings on re-sync.
      add :external_id, :string
    end

    create unique_index(:depots, [:external_id])
  end
end
