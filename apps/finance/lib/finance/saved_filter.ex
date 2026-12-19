defmodule Finance.SavedFilter do
  @moduledoc """
  A named transaction-list filter. `params` stores the URL query parameters
  (`q`, `account_id`, `group_id`, `tag`, `from`, `to`, `all`) so applying a
  filter is a normal `patch` to `/transactions`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "saved_filters" do
    field :name, :string
    field :params, :map, default: %{}

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  def changeset(filter, attrs) do
    filter
    |> cast(attrs, [:name, :params])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 60)
    |> unique_constraint(:name,
      name: :saved_filters_user_id_name_index,
      message: "existiert bereits"
    )
  end
end
