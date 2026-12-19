defmodule Finance.Holding do
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Depot

  @types ~w(Aktie ETF Fonds Anleihe Sonstiges)

  schema "holdings" do
    field :name, :string
    field :isin, :string
    field :wkn, :string
    field :symbol, :string
    field :type, :string, default: "Aktie"
    field :market, :string
    field :quantity, :decimal, default: Decimal.new(0)
    field :nominal, :decimal
    field :purchase_price, :decimal
    field :purchase_date, :date
    field :currency, :string, default: "EUR"
    field :current_price, :decimal
    field :price_updated_at, :utc_datetime
    # Multiplier into EUR for `currency`; `nil` means not converted yet.
    field :fx_rate_eur, :decimal

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :depot, Depot

    timestamps()
  end

  def types, do: @types

  # `depot_id` is set programmatically when creating a holding, so it is not
  # part of `cast` (CLAUDE.md security guideline).
  def changeset(holding, attrs) do
    holding
    |> cast(attrs, [
      :name,
      :isin,
      :wkn,
      :symbol,
      :type,
      :market,
      :quantity,
      :nominal,
      :purchase_price,
      :purchase_date,
      :currency,
      :current_price,
      :price_updated_at,
      :fx_rate_eur
    ])
    |> update_change(:wkn, &normalize_code/1)
    |> update_change(:market, &normalize_blank/1)
    |> validate_required([:name, :type, :quantity, :currency])
    |> validate_inclusion(:type, @types)
    |> validate_number(:quantity, greater_than_or_equal_to: 0)
    |> validate_number(:nominal, greater_than_or_equal_to: 0)
    |> validate_length(:wkn, max: 12)
  end

  @doc """
  Current market value of the holding in its **own** currency:
  `quantity × current_price`. Returns `nil` when no price has been fetched yet.

  This is the per-row display value — use `current_value_eur/1` for anything
  that sums across holdings.
  """
  def current_value(%__MODULE__{current_price: nil}), do: nil

  def current_value(%__MODULE__{current_price: price, quantity: quantity}) do
    Decimal.mult(quantity, price)
  end

  @doc """
  Current market value converted to EUR: `quantity × current_price × fx_rate_eur`.

  Returns `nil` when the value can't be stated in EUR — either no price yet, or
  a foreign currency whose rate hasn't been fetched. Callers must treat `nil` as
  "unknown", never as zero: silently dropping a position would understate the
  portfolio total, which is the one number that has to match the bank.
  """
  def current_value_eur(%__MODULE__{} = holding) do
    with %Decimal{} = native <- current_value(holding),
         %Decimal{} = rate <- eur_rate(holding) do
      Decimal.mult(native, rate)
    else
      _ -> nil
    end
  end

  # A EUR holding needs no stored rate; anything else does.
  defp eur_rate(%__MODULE__{currency: "EUR"}), do: Decimal.new(1)
  defp eur_rate(%__MODULE__{fx_rate_eur: rate}), do: rate

  @doc """
  Returns `true` when the holding is priced but its value can't be expressed in
  EUR — i.e. it would silently drop out of any total.
  """
  def unconverted?(%__MODULE__{} = holding) do
    not is_nil(current_value(holding)) and is_nil(current_value_eur(holding))
  end

  @doc """
  Profit in the security's **own** currency:
  `(current_price - purchase_price) × quantity`.

  Returns `nil` when the position lacks a purchase price or a current price.
  Deliberately not converted to EUR: that needs the FX rate from the purchase
  date, which is not stored — see `Finance.Depots`.
  """
  def profit(%__MODULE__{purchase_price: nil}), do: nil
  def profit(%__MODULE__{current_price: nil}), do: nil

  def profit(%__MODULE__{purchase_price: purchase, current_price: current, quantity: quantity}) do
    current |> Decimal.sub(purchase) |> Decimal.mult(quantity)
  end

  @doc """
  Profit relative to the cost basis, in percent. `nil` without both prices or
  when the purchase price is zero.

  The ratio is per unit, so quantity cancels out — `(current - purchase) /
  purchase`.
  """
  def profit_pct(%__MODULE__{purchase_price: nil}), do: nil
  def profit_pct(%__MODULE__{current_price: nil}), do: nil

  def profit_pct(%__MODULE__{purchase_price: purchase, current_price: current}) do
    if Decimal.equal?(purchase, 0) do
      nil
    else
      current |> Decimal.sub(purchase) |> Decimal.div(purchase) |> Decimal.mult(100)
    end
  end

  # WKNs are six characters and conventionally upper case; accept lower case
  # input but store it normalised.
  defp normalize_code(nil), do: nil

  defp normalize_code(value) when is_binary(value) do
    case value |> String.trim() |> String.upcase() do
      "" -> nil
      code -> code
    end
  end

  defp normalize_code(value), do: value

  defp normalize_blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_blank(value), do: value
end
