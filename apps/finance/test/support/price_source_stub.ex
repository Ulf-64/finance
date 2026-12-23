defmodule Finance.Depots.PriceSourceStub do
  @moduledoc """
  Deterministic test price source — no network, safe across processes (used in
  `Task.async_stream` by `Finance.Depots.refresh_prices/0`).

    * symbol `"FAIL"` → `{:error, :not_found}`
    * symbol `"USD"` → a fixed USD quote of 100.0000
    * FX pairs (`Finance.Depots.Fx.symbol/1`):
      * `"USDEUR=X"` → 0.900000
      * `"GBPEUR=X"` → 1.200000
      * any other pair → `{:error, :not_found}`, so tests can exercise the
        missing-rate path
    * any other non-empty symbol → a fixed EUR quote of 100.0000

  `history/3` and `search/1` answer from the app env, so a test sets the data
  it needs (tests using them must not be async):

    * `:price_stub_history` – `%{symbol => %{currency: _, closes: [{date, decimal}]}}`;
      other symbols → `{:error, :not_found}`
    * `:price_stub_search` – `%{query => [symbol]}`; other queries → `{:ok, []}`
  """

  @behaviour Finance.Depots.PriceSource

  @fx_rates %{"USDEUR=X" => "0.900000", "GBPEUR=X" => "1.200000"}

  @impl true
  def fetch("FAIL"), do: {:error, :not_found}

  def fetch(symbol) when is_binary(symbol) and symbol != "" do
    cond do
      String.ends_with?(symbol, "EUR=X") -> fx(symbol)
      symbol == "USD" -> {:ok, %{price: Decimal.new("100.0000"), currency: "USD"}}
      true -> {:ok, %{price: Decimal.new("100.0000"), currency: "EUR"}}
    end
  end

  def fetch(_), do: {:error, :invalid_symbol}

  @impl true
  def history(symbol, from, to) do
    case Map.fetch(Application.get_env(:finance, :price_stub_history, %{}), symbol) do
      {:ok, series} ->
        closes =
          Enum.filter(series.closes, fn {date, _} ->
            Date.compare(date, from) != :lt and Date.compare(date, to) != :gt
          end)

        {:ok, %{series | closes: closes}}

      :error ->
        {:error, :not_found}
    end
  end

  @impl true
  def search(query) do
    {:ok, Map.get(Application.get_env(:finance, :price_stub_search, %{}), query, [])}
  end

  defp fx(symbol) do
    case Map.fetch(@fx_rates, symbol) do
      {:ok, rate} -> {:ok, %{price: Decimal.new(rate), currency: "EUR"}}
      :error -> {:error, :not_found}
    end
  end
end
