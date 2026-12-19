defmodule Finance.Depots.PriceSource do
  @moduledoc """
  Behaviour for fetching a security's current quote by ticker symbol.

  Swapped via `config :finance, :price_source, ...` — `YahooClient` in
  dev/prod, a deterministic stub in tests (so tests never hit the network).
  """

  @callback fetch(symbol :: String.t()) ::
              {:ok, %{price: Decimal.t(), currency: String.t()}} | {:error, term()}

  @doc "Returns the configured price source module."
  def impl, do: Application.get_env(:finance, :price_source, Finance.Depots.YahooClient)
end
