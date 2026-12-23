defmodule Finance.Depots.PriceSource do
  @moduledoc """
  Behaviour for fetching a security's quotes by ticker symbol and for finding
  the symbol of an ISIN or name.

  Swapped via `config :finance, :price_source, ...` — `YahooClient` in
  dev/prod, a deterministic stub in tests (so tests never hit the network).
  """

  @callback fetch(symbol :: String.t()) ::
              {:ok, %{price: Decimal.t(), currency: String.t()}} | {:error, term()}

  @doc """
  Daily closes of `symbol` from `from` to `to`, oldest first, in the quote
  currency.
  """
  @callback history(symbol :: String.t(), from :: Date.t(), to :: Date.t()) ::
              {:ok, %{currency: String.t(), closes: [{Date.t(), Decimal.t()}]}}
              | {:error, term()}

  @doc "Ticker symbols matching an ISIN or a name, best match first."
  @callback search(query :: String.t()) :: {:ok, [String.t()]} | {:error, term()}

  @doc "Returns the configured price source module."
  def impl, do: Application.get_env(:finance, :price_source, Finance.Depots.YahooClient)
end
