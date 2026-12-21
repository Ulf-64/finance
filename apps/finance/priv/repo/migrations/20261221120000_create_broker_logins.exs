defmodule Finance.Repo.Migrations.CreateBrokerLogins do
  use Ecto.Migration

  @moduledoc """
  The login id (access number, phone number, user name) of a broker or bank
  login without FinTS (Comdirect, Trade Republic, Hanseatic Bank), one per
  user and provider. PINs are never stored here; see
  `Finance.Banking.PinCache`.
  """

  def change do
    create table(:broker_logins) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :login_id, :string, null: false

      timestamps()
    end

    create unique_index(:broker_logins, [:user_id, :provider])
  end
end
