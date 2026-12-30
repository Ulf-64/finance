defmodule Finance.Merchants.Assignment do
  @moduledoc """
  Assigns bookings to a merchant: every booking whose `expression` (rule
  syntax, see `Finance.Rule.Expression`) matches gets `name` as its merchant
  instead of the counterparty.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Rule.Expression

  schema "merchant_assignments" do
    field :expression, :string
    field :name, :string

    # Parsed `expression`, set when assignments are applied in bulk.
    field :compiled, :any, virtual: true

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @doc "`user_id` is set when building the struct, never cast."
  def changeset(assignment, attrs) do
    assignment
    |> cast(attrs, [:expression, :name])
    |> update_change(:expression, &String.trim/1)
    |> update_change(:name, &String.trim/1)
    |> validate_required([:expression, :name])
    |> validate_length(:name, max: 140)
    |> validate_change(:expression, fn :expression, source ->
      case Expression.parse(source) do
        {:ok, _ast} -> []
        {:error, message} -> [expression: message]
      end
    end)
  end
end
