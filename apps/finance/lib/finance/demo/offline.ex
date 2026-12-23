defmodule Finance.Demo.Offline do
  @moduledoc """
  Price and icon source for demo mode: answers every request with an error
  instead of reaching the network, so a public demo never fetches quotes or
  logos on behalf of its visitors.

  Shaped like `Finance.Depots.PriceSource` and `Finance.Merchants.IconSource`.
  It declares neither behaviour, because both define `fetch/1` and the
  compiler rejects conflicting callbacks.
  """

  @doc "Always `{:error, :demo_mode}`."
  def fetch(_symbol_or_url), do: {:error, :demo_mode}

  @doc "Always `{:error, :demo_mode}`."
  def history(_symbol, _from, _to), do: {:error, :demo_mode}

  @doc "Always `{:error, :demo_mode}`."
  def search(_query), do: {:error, :demo_mode}
end
