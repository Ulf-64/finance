defmodule Finance.Banking.EnableBanking do
  @moduledoc """
  Enable Banking API client (PSD2 account information).

  Authentication is a short-lived RS256 JWT per request: the application id is
  sent as the JWT `kid`, the private key signs the claims. The token grants
  access to the application, not to a customer's accounts — a customer's
  accounts only become readable after they approved a session through their
  bank (`start_auth/3` + `complete_auth/1`).

  Configuration (`config :finance, :enable_banking`):

      app_id            # application id from the Enable Banking control panel
      private_key       # PEM string
      private_key_path  # alternative to private_key
      base_url          # defaults to https://api.enablebanking.com
      audience          # defaults to the base_url host
  """

  @behaviour Finance.Banking.Source
  @behaviour Finance.Banking.PaymentSource

  require Logger

  @default_base_url "https://api.enablebanking.com"
  @jwt_lifetime_seconds 3600

  # Used when an ASPSP does not advertise `maximum_consent_validity`.
  @default_consent_validity_seconds 90 * 24 * 60 * 60

  @impl true
  def provider, do: "enable_banking"

  @impl true
  def list_aspsps(country) do
    case request(:get, "/aspsps", params: [country: country]) do
      {:ok, %{"aspsps" => aspsps}} when is_list(aspsps) -> {:ok, aspsps}
      {:ok, aspsps} when is_list(aspsps) -> {:ok, aspsps}
      {:ok, other} -> {:error, {:enable_banking, :unexpected_aspsps, other}}
      {:error, _} = error -> error
    end
  end

  @impl true
  def start_auth(aspsp, redirect_url, state) do
    body = %{
      "access" => %{
        "balances" => true,
        "transactions" => true,
        "valid_until" => consent_valid_until(aspsp)
      },
      "aspsp" => %{
        "country" => field(aspsp, "country") || "DE",
        "name" => field(aspsp, "name")
      },
      "psu_type" => "personal",
      "redirect_url" => redirect_url,
      "state" => state
    }

    case request(:post, "/auth", json: body) do
      {:ok, %{"url" => url}} -> {:ok, %{url: url}}
      {:ok, other} -> {:error, {:enable_banking, :unexpected_auth, other}}
      {:error, _} = error -> error
    end
  end

  @impl true
  def complete_auth(code) do
    case request(:post, "/sessions", json: %{"code" => code}) do
      {:ok, %{} = body} ->
        {:ok,
         %{
           session_id: body["session_id"],
           valid_until: parse_valid_until(get_in(body, ["access", "valid_until"])),
           accounts: body["accounts"] || []
         }}

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def fetch_balances(account_uid) do
    request(:get, "/accounts/#{account_uid}/balances")
  end

  @impl true
  def fetch_transactions(account_uid, opts) do
    params =
      opts
      |> Keyword.take([:date_from, :date_to, :continuation_key])
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case request(:get, "/accounts/#{account_uid}/transactions", params: params) do
      {:ok, %{} = body} ->
        {:ok,
         %{
           transactions: body["transactions"] || [],
           continuation_key: body["continuation_key"]
         }}

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def delete_session(session_id) do
    case request(:delete, "/sessions/#{session_id}") do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end

  ## Payments (PIS)

  @impl true
  def start_payment(payment) do
    case request(:post, "/payments", json: payment_body(payment)) do
      {:ok, %{"payment_id" => payment_id} = body} ->
        {:ok,
         %{
           payment_id: payment_id,
           url: body["url"],
           status: body["status"]
         }}

      {:ok, other} ->
        {:error, {:enable_banking, :unexpected_payment, other}}

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def fetch_payment(payment_id) do
    case request(:get, "/payments/#{payment_id}") do
      {:ok, %{} = body} ->
        {:ok,
         %{
           status: body["status"],
           final_status: body["final_status"] == true,
           status_reason:
             get_in(body, ["status_reason_information", "status_reason_description"]),
           raw: body
         }}

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def delete_payment(payment_id) do
    case request(:delete, "/payments/#{payment_id}") do
      {:ok, _} -> :ok
      {:error, {:enable_banking, 404, _}} -> :ok
      {:error, _} = error -> error
    end
  end

  defp payment_body(payment) do
    transactions = Enum.map(payment.transactions, &transaction_body/1)

    credit_transfer =
      %{"credit_transfer_transaction" => transactions}
      |> maybe_put_map("debtor_account", debtor_account(payment.debtor))

    %{
      "aspsp" => %{
        "name" => payment.aspsp.name,
        "country" => payment.aspsp.country
      },
      "payment_request" => credit_transfer,
      "payment_type" => payment.payment_type,
      "psu_type" => "personal",
      "redirect_url" => payment.redirect_url,
      "state" => payment.state
    }
  end

  defp transaction_body(transaction) do
    %{
      "beneficiary" => %{
        "creditor" => %{"name" => transaction.name},
        "creditor_account" => %{
          "identification" => transaction.iban,
          "scheme_name" => "IBAN"
        }
      },
      "instructed_amount" => %{
        "amount" => Decimal.to_string(transaction.amount, :normal),
        "currency" => transaction.currency
      }
    }
    |> maybe_put_map(
      "remittance_information",
      presence(transaction.remittance) && [transaction.remittance]
    )
    |> maybe_put_map("payment_id", payment_identification(transaction.end_to_end_id))
    |> maybe_put_map(
      "requested_execution_date",
      date_string(transaction.requested_execution_date)
    )
  end

  defp debtor_account(%{iban: iban}) when is_binary(iban) do
    %{"identification" => iban, "scheme_name" => "IBAN"}
  end

  defp debtor_account(_debtor), do: nil

  defp payment_identification(nil), do: nil
  defp payment_identification(end_to_end_id), do: %{"end_to_end_id" => end_to_end_id}

  defp presence(nil), do: nil
  defp presence(""), do: nil
  defp presence(value), do: value

  defp date_string(%Date{} = date), do: Date.to_iso8601(date)
  defp date_string(_), do: nil

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)

  ## HTTP

  defp request(method, path, opts \\ []) do
    with {:ok, token} <- token() do
      req =
        Req.new(
          base_url: base_url(),
          headers: [
            {"authorization", "Bearer #{token}"},
            {"accept", "application/json"}
          ],
          receive_timeout: 30_000,
          retry: false
        )

      request_opts =
        [method: method, url: path]
        |> maybe_put(:params, Keyword.get(opts, :params))
        |> maybe_put(:json, Keyword.get(opts, :json))

      case Req.request(req, request_opts) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %{status: status, body: body}} ->
          {:error, {:enable_banking, status, body}}

        {:error, reason} ->
          {:error, {:enable_banking, reason}}
      end
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  ## JWT

  defp token do
    with {:ok, app_id} <- config(:app_id),
         {:ok, pem} <- private_key() do
      now = System.system_time(:second)

      claims = %{
        "iss" => "enablebanking.com",
        "aud" => audience(),
        "iat" => now,
        "exp" => now + @jwt_lifetime_seconds
      }

      jwk = JOSE.JWK.from_pem(pem)

      {_jws, %{"protected" => protected, "payload" => payload, "signature" => signature}} =
        JOSE.JWT.sign(jwk, %{"alg" => "RS256", "kid" => app_id}, claims)

      {:ok, "#{protected}.#{payload}.#{signature}"}
    end
  end

  defp config(key) do
    case Application.get_env(:finance, :enable_banking, []) |> Keyword.get(key) do
      nil -> {:error, :not_configured}
      "" -> {:error, :not_configured}
      value -> {:ok, value}
    end
  end

  defp private_key do
    cond do
      pem = Application.get_env(:finance, :enable_banking, [])[:private_key] ->
        {:ok, pem}

      path = Application.get_env(:finance, :enable_banking, [])[:private_key_path] ->
        File.read(path)

      true ->
        {:error, :not_configured}
    end
  end

  defp base_url do
    Application.get_env(:finance, :enable_banking, [])[:base_url] || @default_base_url
  end

  # Enable Banking rejects `POST /auth` without an explicit `valid_until`. The
  # value must stay within the ASPSP's advertised maximum consent validity.
  defp consent_valid_until(aspsp) do
    seconds = field(aspsp, "maximum_consent_validity") || @default_consent_validity_seconds

    DateTime.utc_now()
    |> DateTime.add(seconds, :second)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp audience do
    Application.get_env(:finance, :enable_banking, [])[:audience] ||
      URI.parse(base_url()).host
  end

  defp parse_valid_until(nil), do: nil

  defp parse_valid_until(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> DateTime.truncate(datetime, :second)
      _ -> nil
    end
  end

  # Provider payloads use string keys, but callers in the app build ASPSP maps
  # from a JSON decode as well; keep a small escape hatch for atom-keyed maps
  # in tests.
  defp field(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, String.to_existing_atom(key))
  rescue
    ArgumentError -> nil
  end

  defp field(_map, _key), do: nil
end
