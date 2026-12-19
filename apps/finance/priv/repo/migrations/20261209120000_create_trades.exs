defmodule Finance.Repo.Migrations.CreateTrades do
  use Ecto.Migration

  @moduledoc """
  Individual securities trades per depot, imported from the brokers.

  Holdings only keep the current position and are replaced on every sync, so
  they cannot answer which lots a sale consumed. Trades are the basis for the
  FIFO matching of the capital gains tax estimate.

  `[depot_id, source, external_id]` is unique so a re-sync is idempotent.
  """

  def change do
    create table(:trades) do
      add :depot_id, references(:depots, on_delete: :delete_all), null: false
      add :isin, :string, null: false
      add :name, :string, null: false
      add :asset_class, :string, null: false
      add :side, :string, null: false
      add :quantity, :decimal, null: false
      add :price, :decimal, null: false
      add :currency, :string, null: false
      add :fees, :decimal, null: false
      # Multiplier from `currency` into EUR at the trade date; NULL means not
      # converted yet (same convention as holdings.fx_rate_eur).
      add :fx_rate_eur, :decimal
      add :executed_at, :utc_datetime, null: false
      add :source, :string, null: false
      add :external_id, :string, null: false

      timestamps()
    end

    create unique_index(:trades, [:depot_id, :source, :external_id])
    create index(:trades, [:depot_id, :isin, :executed_at])
  end
end
