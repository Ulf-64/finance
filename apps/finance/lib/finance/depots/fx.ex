defmodule Finance.Depots.Fx do
  @moduledoc """
  Exchange rates into EUR for depot valuation.

  Reuses `Finance.Depots.PriceSource` instead of adding a second HTTP client:
  Yahoo quotes currency pairs as ordinary symbols, so `USDEUR=X` returns the
  USD→EUR multiplier the same way `AAPL` returns a share price. That also means
  the test stub and the configurable base URL apply here unchanged.

  Rates are fetched per *currency*, not per holding — a depot with twelve US
  positions costs one request.
  """

  alias Finance.Depots.PriceSource

  @doc """
  Rate multiplying an amount in `currency` into EUR.

  `EUR` short-circuits to 1 without a request.
  """
  @spec rate_to_eur(String.t()) :: {:ok, Decimal.t()} | {:error, term()}
  def rate_to_eur("EUR"), do: {:ok, Decimal.new(1)}

  def rate_to_eur(currency) when is_binary(currency) and currency != "" do
    case PriceSource.impl().fetch(symbol(currency)) do
      {:ok, %{price: %Decimal{} = rate}} -> validate(rate)
      {:ok, _} -> {:error, :no_rate}
      {:error, reason} -> {:error, reason}
    end
  end

  def rate_to_eur(_), do: {:error, :invalid_currency}

  @doc """
  Fetches every distinct currency once and returns `%{currency => rate}`.

  Currencies whose rate couldn't be fetched are simply absent from the map —
  callers must not fall back to 1 for them, since that would quietly value a
  dollar as a euro.
  """
  @spec rates_to_eur([String.t()]) :: %{String.t() => Decimal.t()}
  def rates_to_eur(currencies) when is_list(currencies) do
    currencies
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.flat_map(fn currency ->
      case rate_to_eur(currency) do
        {:ok, rate} -> [{currency, rate}]
        {:error, _} -> []
      end
    end)
    |> Map.new()
  end

  @doc "Yahoo's symbol for the `<currency>`→EUR pair."
  @spec symbol(String.t()) :: String.t()
  def symbol(currency), do: String.upcase(currency) <> "EUR=X"

  # A zero or negative rate would zero out or invert a position's value. Treat
  # it as a bad response rather than writing it to the database.
  defp validate(rate) do
    if Decimal.positive?(rate), do: {:ok, rate}, else: {:error, :implausible_rate}
  end
end
