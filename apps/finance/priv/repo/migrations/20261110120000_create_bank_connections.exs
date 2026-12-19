defmodule Finance.Repo.Migrations.CreateBankConnections do
  use Ecto.Migration

  def change do
    create table(:bank_connections) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :provider_session_id, :string
      add :institution_id, :string
      add :aspsp_name, :string
      add :aspsp_country, :string, size: 2
      add :state, :string
      add :status, :string, null: false, default: "pending"
      add :consent_valid_until, :utc_datetime
      add :last_synced_at, :utc_datetime
      add :last_error, :text
      add :metadata, :map

      timestamps()
    end

    create index(:bank_connections, [:user_id])
    create index(:bank_connections, [:status])

    create unique_index(:bank_connections, [:user_id, :provider, :provider_session_id],
             where: "provider_session_id IS NOT NULL",
             name: :bank_connections_user_provider_session_index
           )

    create unique_index(:bank_connections, [:state], where: "state IS NOT NULL")
  end
end
