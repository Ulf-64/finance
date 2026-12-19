defmodule Finance.AccountGroup do
  @moduledoc """
  A group of accounts, as in MoneyMoney. Groups form a tree via `parent` and
  contain accounts (`Finance.Account`). Names are unique among siblings.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "account_groups" do
    field :name, :string
    field :icon, :string
    field :sort, :integer, default: 0
    field :perspective, :string
    field :expanded, :boolean, default: true
    field :sidebar, :boolean, default: true

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :user, Finance.Accounts.User
    belongs_to :parent, __MODULE__
    has_many :children, __MODULE__, foreign_key: :parent_id
    has_many :accounts, Finance.Account, foreign_key: :account_group_id

    timestamps()
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :parent_id, :icon, :sort, :perspective, :expanded, :sidebar])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_length(:icon, max: 60)
    |> validate_length(:perspective, max: 60)
    |> validate_number(:sort, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:parent_id)
    |> unique_constraint(:name,
      name: :account_groups_user_id_parent_id_name_index,
      message: "gibt es auf dieser Ebene schon"
    )
  end
end
