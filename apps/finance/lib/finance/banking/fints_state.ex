defmodule Finance.Banking.FinTSState do
  @moduledoc """
  Native FinTS state of one bank connection.

  The BPD/UPD and the system id live here instead of in
  `bank_connections.metadata`, so the metadata field stays small. One row per
  connection.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "fints_states" do
    belongs_to :bank_connection, Finance.Banking.BankConnection

    field :system_id, :string
    field :user_id, :string
    field :customer_id, :string
    field :endpoint, :string
    field :product_name, :string
    field :product_version, :string
    field :bpd, :map
    field :upd, :map
    field :bpd_version, :integer
    field :upd_version, :integer
    field :tan_method, :string

    timestamps()
  end

  @fields ~w(
    bank_connection_id system_id user_id customer_id endpoint
    product_name product_version bpd upd bpd_version upd_version tan_method
  )a

  def changeset(state, attrs) do
    state
    |> cast(attrs, @fields)
    |> validate_required([:bank_connection_id])
    |> unique_constraint(:bank_connection_id)
  end
end
