defmodule Finance.Tax.YearEndPrice do
  @moduledoc """
  Looks up the price of a fund unit in EUR at the end of a year, for the
  Vorabpauschale: the ISIN's listings from `Finance.Depots.PriceSource`, and
  the last close up to 31 December of the first listing that has one. A
  listing quoted in EUR is preferred; otherwise the close is converted with
  the exchange rate of the same day.
  """

  alias Finance.Depots.Fx
  alias Finance.Depots.PriceSource

  # Enough trading days to cover the holidays at the end of the year.
  @lookback_days 14

  @doc "Returns `{:ok, price_eur}` or `{:error, :not_found}`."
  def fetch(isin, year) do
    to = Date.new!(year, 12, 31)
    from = Date.add(to, -@lookback_days)

    closes =
      isin
      |> symbols()
      |> Enum.flat_map(fn symbol ->
        case PriceSource.impl().history(symbol, from, to) do
          {:ok, %{currency: currency, closes: [_ | _] = closes}} ->
            [{currency, List.last(closes)}]

          _ ->
            []
        end
      end)

    case Enum.find(closes, &(elem(&1, 0) == "EUR")) || List.first(closes) do
      {"EUR", {_date, close}} -> {:ok, close}
      {currency, {date, close}} -> convert(close, currency, date, from, to)
      nil -> {:error, :not_found}
    end
  end

  defp symbols(isin) do
    case PriceSource.impl().search(isin) do
      {:ok, symbols} -> symbols
      {:error, _} -> []
    end
  end

  defp convert(close, currency, date, from, to) do
    with {:ok, %{closes: rates}} <- PriceSource.impl().history(Fx.symbol(currency), from, to),
         {_date, rate} <-
           rates |> Enum.filter(&(Date.compare(elem(&1, 0), date) != :gt)) |> List.last() do
      {:ok, Decimal.mult(close, rate)}
    else
      _ -> {:error, :not_found}
    end
  end
end
