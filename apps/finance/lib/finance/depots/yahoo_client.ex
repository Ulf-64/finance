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
