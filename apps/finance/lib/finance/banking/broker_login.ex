defmodule Finance.Banking.BrokerLogin do
  @moduledoc """
  The stored login id of a broker or bank login without FinTS, one per user
  and provider (see `Finance.Banking.BrokerLogins`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @providers ~w(comdirect trade_republic hanseatic)

  schema "broker_logins" do
    field :provider, :string
    field :login_id, :string, redact: true

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  def providers, do: @providers

  def changeset(login, attrs) do
    login
    |> cast(attrs, [:provider, :login_id])
    |> update_change(:login_id, &String.trim/1)
    |> validate_required([:provider, :login_id])
    |> validate_inclusion(:provider, @providers)
    |> validate_length(:login_id, max: 60)
    |> unique_constraint([:user_id, :provider])
  end
end
