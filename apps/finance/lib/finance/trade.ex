defmodule Finance.Trade do
  @moduledoc """
  One securities trade (buy or sell) in a depot, as delivered by a broker.

  `asset_class` decides the loss pot of the tax estimate: `share` gains and
  losses are kept apart from `fund` and `other`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Depot

  @asset_classes ~w(share fund other)
  @sides ~w(buy sell)
  @sources ~w(trade_republic comdirect)

  schema "trades" do
    field :isin, :string
    field :name, :string
    field :asset_class, :string
    field :side, :string
    field :quantity, :decimal
    field :price, :decimal
    field :currency, :string, default: "EUR"
    field :fees, :decimal, default: Decimal.new(0)
    field :fx_rate_eur, :decimal
    field :executed_at, :utc_datetime
    field :source, :string
    field :external_id, :string

    belongs_to :depot, Depot

    timestamps()
  end

  # `depot_id` is set programmatically by `Finance.Trades`, never cast.
  def changeset(trade, attrs) do
    trade
    |> cast(attrs, [
      :isin,
      :name,
      :asset_class,
      :side,
      :quantity,
      :price,
      :currency,
      :fees,
      :fx_rate_eur,
      :executed_at,
      :source,
      :external_id
    ])
    |> update_change(:isin, &normalize_isin/1)
    |> validate_required([
      :isin,
      :name,
      :asset_class,
      :side,
      :quantity,
      :price,
      :currency,
      :fees,
      :executed_at,
      :source,
      :external_id
    ])
    |> validate_inclusion(:asset_class, @asset_classes)
    |> validate_inclusion(:side, @sides)
    |> validate_inclusion(:source, @sources)
    |> validate_number(:quantity, greater_than: 0)
    |> validate_number(:price, greater_than_or_equal_to: 0)
    |> validate_number(:fees, greater_than_or_equal_to: 0)
    |> validate_number(:fx_rate_eur, greater_than: 0)
    |> validate_length(:isin, is: 12)
    |> unique_constraint([:depot_id, :source, :external_id])
  end

  defp normalize_isin(value) when is_binary(value), do: value |> String.trim() |> String.upcase()
  defp normalize_isin(value), do: value
end
