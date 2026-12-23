defmodule Finance.Depots.YahooClient do
  @moduledoc """
  Fetches quotes from Yahoo Finance's keyless chart endpoint by ticker symbol
  (e.g. `SAP.DE`, `VWCE.DE`, `AAPL`).

  This is an unofficial endpoint — fine for a personal app, but it carries no
  SLA and may change. The base URL is configurable so it can be pointed
  elsewhere.
  """

  @behaviour Finance.Depots.PriceSource

  @user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) finance_umbrella"

  @impl true
  def fetch(symbol) when is_binary(symbol) and symbol != "" do
    url = base_url() <> "/v8/finance/chart/" <> URI.encode(symbol)

    case Req.get(url, headers: [{"user-agent", @user_agent}], receive_timeout: 10_000) do
      {:ok, %Req.Response{status: 200, body: body}} -> parse(body)
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  def fetch(_), do: {:error, :invalid_symbol}

  @impl true
  def history(symbol, %Date{} = from, %Date{} = to) when is_binary(symbol) and symbol != "" do
    params = [
      period1: unix(from),
      period2: unix(Date.add(to, 1)),
      interval: "1d"
    ]

    case get("/v8/finance/chart/" <> URI.encode(symbol), params) do
      {:ok, body} -> parse_history(body)
      error -> error
    end
  end

  def history(_symbol, _from, _to), do: {:error, :invalid_symbol}

  @impl true
  def search(query) when is_binary(query) and query != "" do
    case get("/v1/finance/search", q: query, quotesCount: 8, newsCount: 0) do
      {:ok, %{"quotes" => quotes}} when is_list(quotes) ->
        {:ok, for(%{"symbol" => symbol} <- quotes, do: symbol)}

      {:ok, _} ->
        {:error, :unexpected_response}

      error ->
        error
    end
  end

  def search(_query), do: {:error, :invalid_query}

  defp get(path, params) do
    case Req.get(base_url() <> path,
           params: params,
           headers: [{"user-agent", @user_agent}],
           receive_timeout: 10_000
         ) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse_history(%{"chart" => %{"result" => [result | _]}}) do
    meta = Map.get(result, "meta", %{})
    offset = Map.get(meta, "gmtoffset", 0)
    timestamps = Map.get(result, "timestamp") || []
    closes = get_in(result, ["indicators", "quote", Access.at(0), "close"]) || []

    {currency, divisor} = minor_unit(Map.get(meta, "currency", "EUR"))

    series =
      timestamps
      |> Enum.zip(closes)
      |> Enum.filter(fn {_ts, close} -> is_number(close) end)
      |> Enum.map(fn {ts, close} ->
        date = (ts + offset) |> DateTime.from_unix!() |> DateTime.to_date()
        {date, close |> to_decimal() |> Decimal.div(divisor)}
      end)

    {:ok, %{currency: currency, closes: series}}
  end

  defp parse_history(_), do: {:error, :unexpected_response}

  # London quotes in pence ("GBp"); everything else downstream expects GBP.
  defp minor_unit("GBp"), do: {"GBP", 100}
  defp minor_unit(currency), do: {currency, 1}

  defp unix(%Date{} = date),
    do: date |> DateTime.new!(~T[00:00:00], "Etc/UTC") |> DateTime.to_unix()

  defp parse(%{"chart" => %{"result" => [result | _]}}) do
    meta = Map.get(result, "meta", %{})
    price = Map.get(meta, "regularMarketPrice")
    currency = Map.get(meta, "currency", "EUR")

    case price do
      n when is_number(n) -> {:ok, %{price: to_decimal(n), currency: currency}}
      _ -> {:error, :no_price}
    end
  end

  defp parse(_), do: {:error, :unexpected_response}

  defp to_decimal(n) when is_integer(n), do: Decimal.new(n)
  defp to_decimal(n) when is_float(n), do: n |> Decimal.from_float() |> Decimal.round(4)

  defp base_url do
    Application.get_env(:finance, :yahoo_base_url, "https://query1.finance.yahoo.com")
  end
end
