defmodule Finance.Merchants.Name do
  @moduledoc """
  A display name the user gave one merchant key. The key stays the grouping
  token; this only changes what /merchants shows.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "merchant_names" do
    field :merchant_key, :string
    field :name, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @doc "`user_id` and `merchant_key` are set when building the struct, never cast."
  def changeset(name, attrs) do
    name
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 140)
    |> unique_constraint([:user_id, :merchant_key])
  end
end
