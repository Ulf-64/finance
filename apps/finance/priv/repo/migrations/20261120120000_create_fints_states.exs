defmodule Finance.Repo.Migrations.CreateFinTSStates do
  use Ecto.Migration

  def change do
    create table(:fints_states) do
      add :bank_connection_id, references(:bank_connections, on_delete: :delete_all), null: false
      add :system_id, :string
      add :user_id, :string
      add :customer_id, :string
      add :endpoint, :string
      add :product_name, :string
      add :product_version, :string
      add :bpd, :map
      add :upd, :map
      add :bpd_version, :integer
      add :upd_version, :integer
      add :tan_method, :string

      timestamps()
    end

    create unique_index(:fints_states, [:bank_connection_id])
  end
end
