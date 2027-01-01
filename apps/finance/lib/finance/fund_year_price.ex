defmodule Finance.FundYearPrice do
  @moduledoc """
  The price of one fund unit in EUR at the end of a calendar year, for the
  Vorabpauschale (`Finance.Tax.Vorabpauschale`). The price at the start of a
  year is the one at the end of the year before. `source` is `yahoo` (fetched)
  or `manual` (entered by the user).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @sources ~w(yahoo manual)

  schema "fund_year_prices" do
    field :isin, :string
    field :year, :integer
    field :price_eur, :decimal
    field :source, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  # `user_id` is set programmatically by `Finance.Tax`, never cast.
  def changeset(price, attrs) do
    price
    |> cast(attrs, [:isin, :year, :price_eur, :source])
    |> update_change(:isin, &String.upcase(String.trim(&1)))
    |> validate_required([:isin, :year, :price_eur, :source])
    |> validate_length(:isin, is: 12)
    |> validate_number(:year, greater_than_or_equal_to: 2017, less_than_or_equal_to: 2100)
    |> validate_number(:price_eur, greater_than: 0)
    |> validate_inclusion(:source, @sources)
    |> unique_constraint([:user_id, :isin, :year])
  end
end
