defmodule Finance.Depots.TradeRepublicSource do
  @moduledoc """
  Brokerage source selector for Trade Republic.

  Uses the same `Finance.Depots.BrokerageSource` contract as Comdirect — login
  returns a session, `fetch/3` completes the second factor and returns either
  the depots or the ledger payload. Swapped via `config :finance, :trade_republic_source`
  (`TradeRepublicClient` in dev/prod, a stub in tests).
  """

  @doc "Returns the configured Trade Republic source module."
  def impl,
    do: Application.get_env(:finance, :trade_republic_source, Finance.Depots.TradeRepublicClient)
end
