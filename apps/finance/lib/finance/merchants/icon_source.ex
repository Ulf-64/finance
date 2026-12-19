defmodule Finance.Merchants.IconSource do
  @moduledoc """
  Behaviour for downloading a logo by URL.

  Swapped via `config :finance, :icon_source, ...` — `HttpIconSource` in
  dev/prod, a stub in tests, so the suite never reaches the network. Same shape
  as `Finance.Depots.PriceSource`.
  """

  @callback fetch(url :: String.t()) ::
              {:ok, %{body: binary(), content_type: String.t()}} | {:error, term()}

  @doc "Returns the configured icon source module."
  def impl, do: Application.get_env(:finance, :icon_source, Finance.Merchants.HttpIconSource)
end
