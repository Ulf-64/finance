defmodule Finance.CategoryGroup do
  @moduledoc """
  A group of categories, as in MoneyMoney. Groups form a tree via `parent`
  and contain categories (`Finance.TransactionGroup`). Names are unique
  among siblings.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "category_groups" do
    field :name, :string
    field :color, :string
    # Sums in this group are formed in this currency only
    # (SPECIFICATION.md §6.11.5).
    field :currency, :string, default: "EUR"

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :user, Finance.Accounts.User
    belongs_to :parent, __MODULE__
    has_many :children, __MODULE__, foreign_key: :parent_id
    has_many :categories, Finance.TransactionGroup, foreign_key: :category_group_id

    timestamps()
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :parent_id, :color, :currency])
    |> update_change(:name, &String.trim/1)
    |> update_change(:color, &normalize_color/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_format(:currency, ~r/^[A-Z]{3}$/,
      message: "muss ein dreibuchstabiger Währungscode sein (z.B. EUR)"
    )
    |> validate_format(:color, ~r/^#[0-9a-fA-F]{6}$/,
      message: "muss ein Hex-Wert wie #4f46e5 sein"
    )
    |> foreign_key_constraint(:parent_id)
    |> unique_constraint(:name,
      name: :category_groups_user_id_parent_id_name_index,
      message: "gibt es auf dieser Ebene schon"
    )
  end

  # Accepts `4f46e5` as well as `#4f46e5`; blank clears the color.
  defp normalize_color(nil), do: nil

  defp normalize_color(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      "#" <> _ = hex -> hex
      hex -> "#" <> hex
    end
  end

  defp normalize_color(value), do: value
end
