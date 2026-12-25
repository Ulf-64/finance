defmodule Finance.Banking.StrikeClient do
  @moduledoc """
  Thin read-only client for the Strike API (<https://docs.strike.me>).

  Covers what the balance sync needs:

    * balances (`GET /v1/balances`, scope `partner.balances.read`)
    * exchange rate tickers (`GET /v1/rates/ticker`, scope `partner.rates.ticker`)

  Every function returns `{:ok, body}` with the decoded JSON body or
  `{:error, reason}`:

    * `:missing_token` – no API key configured
    * `{:strike, status, message}` – the API answered with a non-2xx status
    * `{:strike, :transport, reason}` – the request failed on the network

  ## Configuration

      config :finance, :strike,
        api_key: System.get_env("STRIKE_API_KEY"),
        base_url: System.get_env("STRIKE_API_URL")

  `STRIKE_API_KEY` is created in the Strike dashboard; it only needs the read
  scopes above. Without `STRIKE_API_URL` the client talks to
  `https://api.strike.me`.
  """

  require Logger

  @default_base_url "https://api.strike.me"
  @receive_timeout 15_000

  @doc "Whether an API key is configured."
  @spec configured?() :: boolean()
  def configured?, do: match?({:ok, _key}, api_key())

  @doc "Lists the balances per currency (`GET /v1/balances`)."
  @spec balances() :: {:ok, [map()]} | {:error, term()}
  def balances, do: request("/v1/balances")

  @doc "Lists the exchange rates between all supported currencies (`GET /v1/rates/ticker`)."
  @spec ticker() :: {:ok, [map()]} | {:error, term()}
  def ticker, do: request("/v1/rates/ticker")

  defp request(path) do
    with {:ok, key} <- api_key() do
      req =
        Req.new(
          headers: [{"authorization", "Bearer #{key}"}, {"accept", "application/json"}],
          receive_timeout: @receive_timeout,
          retry: false,
          redirect: false
        )

      case Req.get(req, url: base_url() <> path) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %Req.Response{status: status, body: body}} ->
          Logger.warning("Strike API answered #{status} for GET #{path}")
          {:error, {:strike, status, error_message(body)}}

        {:error, reason} ->
          {:error, {:strike, :transport, reason}}
      end
    end
  end

  defp api_key do
    case Application.get_env(:finance, :strike, [])[:api_key] do
      key when is_binary(key) and key != "" -> {:ok, key}
      _missing -> {:error, :missing_token}
    end
  end

  defp base_url do
    (Application.get_env(:finance, :strike, [])[:base_url] || @default_base_url)
    |> String.trim_trailing("/")
  end

  defp error_message(%{"data" => %{"message" => message}}) when is_binary(message), do: message
  defp error_message(%{"message" => message}) when is_binary(message), do: message
  defp error_message(body) when is_binary(body), do: String.slice(body, 0, 200)
  defp error_message(body), do: inspect(body, limit: 10, printable_limit: 200)
end
