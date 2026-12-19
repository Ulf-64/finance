defmodule Finance.FundClass do
  @moduledoc """
  The fund class of one security for one user: `equity` (Aktienfonds),
  `mixed` (Mischfonds) or `none` (no Teilfreistellung).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @classes ~w(equity mixed none)

  schema "fund_classes" do
    field :isin, :string
    field :fund_class, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  def classes, do: @classes

  # `user_id` is set programmatically by `Finance.Tax`, never cast.
  def changeset(fund_class, attrs) do
    fund_class
    |> cast(attrs, [:isin, :fund_class])
    |> update_change(:isin, &String.upcase(String.trim(&1)))
    |> validate_required([:isin, :fund_class])
    |> validate_inclusion(:fund_class, @classes)
    |> validate_length(:isin, is: 12)
    |> unique_constraint([:user_id, :isin])
  end
end
