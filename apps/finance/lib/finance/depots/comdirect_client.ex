defmodule Finance.Depots.ComdirectClient do
  @moduledoc """
  Comdirect REST API brokerage source.

  Implements the documented OAuth2 + session-TAN flow:

    1. `POST /oauth/token` (grant_type=password) — login with Zugangsnummer + PIN.
    2. `GET  /api/session/clients/user/v1/sessions` — read the session identifier.
    3. `POST /api/session/clients/user/v1/sessions/{id}/validate` — requests a
       mobileTAN challenge (forces M_TAN, so an SMS is sent).
    4. `PATCH /api/session/clients/user/v1/sessions/{id}` — activate the session
       TAN; the entered TAN is sent in the `x-once-authentication` header.
    5. `POST /oauth/token` (grant_type=cd_secondary) — the secondary token, the
       only one allowed to call data endpoints.
    6. `GET  /api/brokerage/clients/user/v3/depots` + per depot
       `GET  /api/brokerage/v3/depots/{id}/positions?with-attr=instrument` and
       `GET  /api/brokerage/v3/depots/{id}/transactions?with-attr=instrument`
       (booked buys and sells for the tax estimate; a failure there is logged
       and leaves the positions sync intact).

  Steps 1–3 happen in `login/2`, steps 4–5 in `fetch/3` (after approval),
  followed by step 6. The primary token is scoped to `TWO_FACTOR` only, so
  every data request must use the secondary token; otherwise comdirect answers
  403. Accounts and bookings are not part of this client; they are synced over
  FinTS.

  NOTE: built against the documented API but not verified against the live
  service. Header/body details may need small adjustments after the first real
  run. PIN and tokens are never logged.
  """

  @behaviour Finance.Depots.BrokerageSource

  require Logger

  @default_base_url "https://api.comdirect.de"

  @impl true
  def login(zugangsnummer, pin) when is_binary(zugangsnummer) and is_binary(pin) do
    # sessionId must be <=32 chars, hex only — strip the UUID dashes.
    session_id = Ecto.UUID.generate() |> String.replace("-", "")

    with {:ok, tokens} <- oauth_password(zugangsnummer, pin),
         {:ok, identifier} <- get_session(tokens["access_token"], session_id),
         {:ok, challenge_id} <- validate_session(tokens["access_token"], session_id, identifier) do
      {:ok,
       %{
         access_token: tokens["access_token"],
         refresh_token: tokens["refresh_token"],
         session_id: session_id,
         session_identifier: identifier,
         challenge_id: challenge_id
       }}
    end
  end

  @impl true
  def fetch(%{} = session, tan, :depots) do
    with :ok <- activate_session(session, tan),
         {:ok, access_token} <- secondary_token(session.access_token) do
      fetch_part(%{session | access_token: access_token}, :depots)
    end
  end

  defp fetch_part(session, :depots) do
    with {:ok, depots} <- load_depots(session.access_token, session.session_id) do
      {:ok, %{depots: depots}}
    end
  end

  ## Depots

  defp load_depots(access_token, session_id) do
    with {:ok, depots} <- list_depots(access_token, session_id) do
      depots
      |> Enum.reduce_while({:ok, []}, fn depot, {:ok, acc} ->
        case list_positions(access_token, session_id, depot["depotId"]) do
          {:ok, positions} ->
            mapped = %{
              external_id: depot["depotId"],
              display_id: depot["depotDisplayId"] || depot["depotId"],
              positions: Enum.map(positions, &map_position/1),
              trades: load_trades(access_token, session_id, depot["depotId"])
            }

            {:cont, {:ok, [mapped | acc]}}

          {:error, _} = err ->
            {:halt, err}
        end
      end)
      |> case do
        {:ok, list} -> {:ok, Enum.reverse(list)}
        other -> other
      end
    end
  end

  ## Steps

  defp oauth_password(zugangsnummer, pin) do
    post_token(
      grant_type: "password",
      username: zugangsnummer,
      password: pin,
      client_id: client_id(),
      client_secret: client_secret()
    )
  end

  defp secondary_token(access_token) do
    case post_token(
           grant_type: "cd_secondary",
           token: access_token,
           client_id: client_id(),
           client_secret: client_secret()
         ) do
      {:ok, %{"access_token" => token}} -> {:ok, token}
      {:ok, _} -> {:error, {:comdirect, :secondary, :no_token}}
      other -> other
    end
  end

  defp post_token(form) do
    case Req.post(base_url() <> "/oauth/token",
           form: form,
           headers: [{"accept", "application/json"}]
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %{status: status}} -> {:error, {:comdirect, :token, status}}
      {:error, reason} -> {:error, {:comdirect, :token, reason}}
    end
  end

  defp get_session(access_token, session_id) do
    case Req.get(base_url() <> "/api/session/clients/user/v1/sessions",
           headers: session_headers(access_token, session_id)
         ) do
      {:ok, %{status: 200, body: [%{"identifier" => id} | _]}} -> {:ok, id}
      {:ok, %{status: 200, body: %{"identifier" => id}}} -> {:ok, id}
      {:ok, %{status: status}} -> {:error, {:comdirect, :session, status}}
      {:error, reason} -> {:error, {:comdirect, :session, reason}}
    end
  end

  defp validate_session(access_token, session_id, identifier) do
    url = base_url() <> "/api/session/clients/user/v1/sessions/#{identifier}/validate"

    body = %{identifier: identifier, sessionTanActive: true, activated2FA: true}

    # Force mobileTAN so an SMS is sent regardless of the account's default
    # TAN method (§2.3: re-request with x-once-authentication-info {"typ":...}).
    headers =
      session_headers(access_token, session_id) ++
        [{"x-once-authentication-info", Jason.encode!(%{typ: "M_TAN"})}]

    case Req.post(url, json: body, headers: headers) do
      {:ok, %{status: status} = resp} when status in [200, 201] ->
        with [info | _] <- Req.Response.get_header(resp, "x-once-authentication-info"),
             {:ok, %{"id" => challenge_id}} <- Jason.decode(info) do
          {:ok, challenge_id}
        else
          _ -> {:error, {:comdirect, :validate, :no_challenge}}
        end

      {:ok, %{status: status}} ->
        {:error, {:comdirect, :validate, status}}

      {:error, reason} ->
        {:error, {:comdirect, :validate, reason}}
    end
  end

  defp activate_session(session, tan) do
    url = base_url() <> "/api/session/clients/user/v1/sessions/#{session.session_identifier}"

    headers =
      session_headers(session.access_token, session.session_id) ++
        [{"x-once-authentication-info", Jason.encode!(%{id: session.challenge_id})}] ++
        tan_header(tan)

    body = %{identifier: session.session_identifier, sessionTanActive: true, activated2FA: true}

    case Req.patch(url, json: body, headers: headers) do
      {:ok, %{status: status}} when status in [200, 204] -> :ok
      {:ok, %{status: status}} -> {:error, {:comdirect, :activate, status}}
      {:error, reason} -> {:error, {:comdirect, :activate, reason}}
    end
  end

  defp list_depots(access_token, session_id) do
    get_json(access_token, session_id, "/api/brokerage/clients/user/v3/depots", :depots)
    |> values()
  end

  defp list_positions(access_token, session_id, depot_id) do
    path = "/api/brokerage/v3/depots/#{depot_id}/positions?with-attr=instrument"
    get_json(access_token, session_id, path, :positions) |> values()
  end

  defp load_trades(access_token, session_id, depot_id) do
    path = "/api/brokerage/v3/depots/#{depot_id}/transactions?with-attr=instrument"

    case get_json(access_token, session_id, path, :transactions) |> values() do
      {:ok, transactions} ->
        Enum.flat_map(transactions, &map_trade/1)

      {:error, reason} ->
        Logger.warning("Comdirect: depot transactions not loaded: #{inspect(reason)}")
        []
    end
  end

  defp values({:ok, %{"values" => values}}) when is_list(values), do: {:ok, values}
  defp values({:ok, _body}), do: {:ok, []}
  defp values(other), do: other

  defp get_json(access_token, session_id, path, context) do
    case Req.get(base_url() <> path,
           headers: session_headers(access_token, session_id)
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %{status: status}} -> {:error, {:comdirect, context, status}}
      {:error, reason} -> {:error, {:comdirect, context, reason}}
    end
  end

  ## Mapping

  defp map_position(position) do
    instrument = position["instrument"] || %{}
    static_data = instrument["staticData"] || %{}
    {price, price_currency} = current_price_and_currency(position)

    %{
      name: instrument["name"] || position["wkn"] || "Unbekannt",
      isin: instrument["isin"],
      wkn: position["wkn"] || instrument["wkn"],
      type: map_type(static_data["instrumentType"]),
      quantity: amount_value(position["quantity"]) || Decimal.new(0),
      current_price: price,
      currency: price_currency || static_data["currency"] || "EUR",
      price_updated_at: DateTime.utc_now() |> DateTime.truncate(:second),
      purchase_price: amount_value(position["purchasePrice"])
    }
  end

  # Only booked buys and sells become trades; transfers and other bookings
  # carry no price and do not move the FIFO lots. comdirect does not deliver
  # fees here, so they are 0. Foreign-currency trades get no FX rate and
  # therefore show up as unknown in the tax estimate instead of a guess.
  defp map_trade(%{"transactionType" => type} = transaction) when type in ["BUY", "SELL"] do
    instrument = transaction["instrument"] || %{}
    static_data = instrument["staticData"] || %{}
    price = transaction["executionPrice"] || %{}
    currency = price["unit"] || "EUR"

    attrs = %{
      isin: instrument["isin"],
      name: instrument["name"] || instrument["isin"],
      asset_class: map_asset_class(static_data["instrumentType"]),
      side: if(type == "BUY", do: "buy", else: "sell"),
      quantity: amount_value(transaction["quantity"]),
      price: amount_value(price),
      currency: currency,
      fees: Decimal.new(0),
      fx_rate_eur: if(currency == "EUR", do: Decimal.new(1)),
      executed_at: trade_time(transaction["businessDate"] || transaction["bookingDate"]),
      source: "comdirect",
      external_id: transaction["transactionId"]
    }

    booked? = transaction["bookingStatus"] in [nil, "BOOKED"]
    complete? = Enum.all?([:isin, :quantity, :price, :executed_at, :external_id], &attrs[&1])

    if booked? and complete?, do: [attrs], else: []
  end

  defp map_trade(_transaction), do: []

  defp map_asset_class("SHARE"), do: "share"
  defp map_asset_class(type) when type in ["ETF", "FUND"], do: "fund"
  defp map_asset_class(_), do: "other"

  defp trade_time(date) when is_binary(date) do
    case Date.from_iso8601(String.slice(date, 0, 10)) do
      {:ok, date} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
      _ -> nil
    end
  end

  defp trade_time(_), do: nil

  defp current_price_and_currency(position) do
    case position["currentPrice"] do
      %{"price" => %{"value" => value, "unit" => unit}} -> {to_decimal(value), unit}
      %{"price" => %{"value" => value}} -> {to_decimal(value), nil}
      _ -> {nil, nil}
    end
  end

  defp amount_value(%{"value" => value}), do: to_decimal(value)
  defp amount_value(_), do: nil

  # instrumentType enum from StaticData (§6.2.2): SHARE/BONDS/ETF/FUND/...
  defp map_type("SHARE"), do: "Aktie"
  defp map_type("BONDS"), do: "Anleihe"
  defp map_type("ETF"), do: "ETF"
  defp map_type("FUND"), do: "Fonds"
  defp map_type(_), do: "Sonstiges"

  defp to_decimal(nil), do: nil
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(v) when is_integer(v), do: Decimal.new(v)
  defp to_decimal(v) when is_float(v), do: Decimal.from_float(v)

  defp to_decimal(v) when is_binary(v) do
    case Decimal.parse(v) do
      {decimal, _} -> decimal
      :error -> nil
    end
  end

  ## Headers / config

  # For mobileTAN/photoTAN the entered TAN goes in x-once-authentication. For
  # photoTAN-push the TAN is approved in the app, so the header is omitted.
  defp tan_header(tan) when is_binary(tan) and tan != "", do: [{"x-once-authentication", tan}]
  defp tan_header(_), do: []

  defp session_headers(access_token, session_id) do
    [
      {"authorization", "Bearer " <> access_token},
      {"accept", "application/json"},
      {"x-http-request-info", request_info(session_id)}
    ]
  end

  @doc """
  Builds the `x-http-request-info` header value: a JSON object carrying a stable
  per-session id and a unique-per-request id. Public for testing.
  """
  def request_info(session_id) do
    Jason.encode!(%{clientRequestId: %{sessionId: session_id, requestId: request_id()}})
  end

  defp request_id do
    System.system_time(:microsecond)
    |> rem(1_000_000_000)
    |> Integer.to_string()
    |> String.pad_leading(9, "0")
  end

  defp config, do: Application.get_env(:finance, :comdirect, [])
  defp client_id, do: Keyword.get(config(), :client_id)
  defp client_secret, do: Keyword.get(config(), :client_secret)
  defp base_url, do: Keyword.get(config(), :base_url, @default_base_url)
end
