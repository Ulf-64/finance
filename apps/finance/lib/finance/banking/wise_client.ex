defmodule Finance.Banking.WiseClient do
  @moduledoc """
  Thin client for the Wise Platform REST API.

  Covers the resources needed to read a personal multi-currency account and to
  send money from a Wise balance:

    * profiles (`GET /profiles`, `GET /profiles/{id}`)
    * balances and balance statements
    * recipient accounts
    * quotes, transfers and transfer funding
    * exchange rates
    * activities

  Every function returns `{:ok, body}` with the decoded JSON body or
  `{:error, reason}`:

    * `:missing_token` – no API token configured
    * `{:wise, status, message}` – the API answered with a non-2xx status
    * `{:wise, :transport, reason}` – the request failed on the network

  ## Configuration

      config :finance, :wise,
        api_token: System.get_env("WISE_API_TOKEN"),
        base_url: System.get_env("WISE_API_URL")

  `WISE_API_TOKEN` is a personal API token (Bearer) from
  <https://wise.com/settings/api-tokens> or a partner access token. Without
  `WISE_API_URL` the client talks to the current global API version
  (`https://api.wise.com/2026Q4`); point it to
  `https://api.wise-sandbox.com/2026Q4` for the sandbox.

  Requests are never retried: `POST /transfers` creates a transfer, and a
  silent retry could duplicate a payment. Use `customerTransactionId` for
  idempotency when retrying a failed create yourself.
  """

  require Logger

  @default_base_url "https://api.wise.com/2026Q4"
  @receive_timeout 30_000

  @type profile_id :: integer()
  @type balance_id :: integer()
  @type transfer_id :: integer()
  @type recipient_id :: integer()

  ## Session

  @doc """
  Returns the authenticated user (`GET /me`).
  """
  @spec me() :: {:ok, map()} | {:error, term()}
  def me, do: request(:get, "/me")

  ## Profiles

  @doc "Lists the profiles of the user (`GET /profiles`)."
  @spec list_profiles() :: {:ok, [map()]} | {:error, term()}
  def list_profiles, do: request(:get, "/profiles")

  @doc "Fetches one profile by id (`GET /profiles/{profileId}`)."
  @spec get_profile(profile_id()) :: {:ok, map()} | {:error, term()}
  def get_profile(profile_id), do: request(:get, "/profiles/#{profile_id}")

  ## Balances

  @doc """
  Lists the balances of a profile (`GET /profiles/{profileId}/balances`).

  `types` is a list of `"STANDARD"` and/or `"SAVINGS"` and defaults to
  `["STANDARD"]`; the API requires at least one type.
  """
  @spec list_balances(profile_id(), [String.t()]) :: {:ok, [map()]} | {:error, term()}
  def list_balances(profile_id, types \\ ["STANDARD"]) do
    request(:get, "/profiles/#{profile_id}/balances", params: [types: Enum.join(types, ",")])
  end

  @doc "Fetches one balance (`GET /profiles/{profileId}/balances/{balanceId}`)."
  @spec get_balance(profile_id(), balance_id()) :: {:ok, map()} | {:error, term()}
  def get_balance(profile_id, balance_id) do
    request(:get, "/profiles/#{profile_id}/balances/#{balance_id}")
  end

  @doc """
  Fetches a balance statement as JSON (`GET .../statement.json`).

  Options:

    * `:currency` (required) – currency of the statement, e.g. `"EUR"`
    * `:interval_start` (required) – start of the period (UTC)
    * `:interval_end` (required) – end of the period (UTC)
    * `:type` – `"COMPACT"` (default) or `"FLAT"`
    * `:locale` – two-letter language code

  The period may not exceed 469 days. Both interval values accept an ISO 8601
  string, a `Date`, a `NaiveDateTime` or a `DateTime`.
  """
  @spec balance_statement(profile_id(), balance_id(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def balance_statement(profile_id, balance_id, opts) do
    with {:ok, currency} <- required_param(opts, :currency),
         {:ok, start} <- required_param(opts, :interval_start),
         {:ok, end_date} <- required_param(opts, :interval_end) do
      request(
        :get,
        "/profiles/#{profile_id}/balance-statements/#{balance_id}/statement.json",
        params: [
          currency: currency,
          intervalStart: iso8601(start),
          intervalEnd: iso8601(end_date),
          type: opts[:type],
          statementLocale: opts[:locale]
        ]
      )
    end
  end

  ## Activities

  @doc """
  Lists the activities of a profile (`GET /profiles/{profileId}/activities`).

  Options: `:since`, `:until`, `:status`, `:monetary_resource_type`,
  `:next_cursor`, `:size`.
  """
  @spec list_activities(profile_id(), keyword()) :: {:ok, map()} | {:error, term()}
  def list_activities(profile_id, opts \\ []) do
    request(:get, "/profiles/#{profile_id}/activities",
      params: [
        since: opts[:since],
        until: opts[:until],
        status: opts[:status],
        monetaryResourceType: opts[:monetary_resource_type],
        nextCursor: opts[:next_cursor],
        size: opts[:size]
      ]
    )
  end

  ## Recipients

  @doc """
  Lists the recipient accounts of a profile (`GET /accounts`).
  """
  @spec list_recipients(profile_id()) :: {:ok, [map()]} | {:error, term()}
  def list_recipients(profile_id) do
    request(:get, "/accounts", params: [profileId: profile_id])
  end

  @doc "Fetches one recipient account (`GET /accounts/{accountId}`)."
  @spec get_recipient(recipient_id()) :: {:ok, map()} | {:error, term()}
  def get_recipient(account_id), do: request(:get, "/accounts/#{account_id}")

  @doc """
  Creates a recipient account (`POST /accounts`).

  The body is passed through as documented; the fields in `details` depend on
  the currency and route:

      WiseClient.create_recipient(%{
        "currency" => "EUR",
        "type" => "iban",
        "profile" => 12345,
        "accountHolderName" => "Jane Doe",
        "details" => %{"legalType" => "PRIVATE", "iban" => "DE89..."}
      })
  """
  @spec create_recipient(map()) :: {:ok, map()} | {:error, term()}
  def create_recipient(attrs) when is_map(attrs) do
    request(:post, "/accounts", json: attrs)
  end

  ## Quotes

  @doc """
  Creates an authenticated quote for a transfer
  (`POST /profiles/{profileId}/quotes`).

  The body is passed through, e.g.

      WiseClient.create_quote(12345, %{
        "sourceCurrency" => "EUR",
        "targetCurrency" => "USD",
        "sourceAmount" => 100.0,
        "targetAccount" => 67890,
        "payOut" => "BANK_TRANSFER"
      })
  """
  @spec create_quote(profile_id(), map()) :: {:ok, map()} | {:error, term()}
  def create_quote(profile_id, attrs) when is_map(attrs) do
    request(:post, "/profiles/#{profile_id}/quotes", json: attrs)
  end

  @doc "Fetches one quote (`GET /profiles/{profileId}/quotes/{quoteId}`)."
  @spec get_quote(profile_id(), String.t()) :: {:ok, map()} | {:error, term()}
  def get_quote(profile_id, quote_id) do
    request(:get, "/profiles/#{profile_id}/quotes/#{quote_id}")
  end

  @doc """
  Updates a quote (`PATCH /profiles/{profileId}/quotes/{quoteId}`).

  Used to attach the recipient after creation, for example
  `%{"targetAccount" => 67890}`.
  """
  @spec update_quote(profile_id(), String.t(), map()) :: {:ok, map()} | {:error, term()}
  def update_quote(profile_id, quote_id, attrs) when is_map(attrs) do
    request(:patch, "/profiles/#{profile_id}/quotes/#{quote_id}", json: attrs)
  end

  ## Transfers

  @doc """
  Lists transfers (`GET /transfers`).

  Options: `:profile`, `:status`, `:source_currency`, `:target_currency`,
  `:created_date_start`, `:created_date_end`, `:limit`, `:offset`.
  """
  @spec list_transfers(keyword()) :: {:ok, [map()]} | {:error, term()}
  def list_transfers(opts \\ []) do
    request(:get, "/transfers",
      params: [
        profile: opts[:profile],
        status: opts[:status],
        sourceCurrency: opts[:source_currency],
        targetCurrency: opts[:target_currency],
        createdDateStart: opts[:created_date_start],
        createdDateEnd: opts[:created_date_end],
        limit: opts[:limit],
        offset: opts[:offset]
      ]
    )
  end

  @doc """
  Creates a transfer from a quote (`POST /transfers`).

  `customerTransactionId` is required by Wise for idempotency; pass your own
  UUID so a retry after a timeout does not create a second transfer.
  """
  @spec create_transfer(map()) :: {:ok, map()} | {:error, term()}
  def create_transfer(attrs) when is_map(attrs) do
    request(:post, "/transfers", json: attrs)
  end

  @doc "Fetches one transfer (`GET /transfers/{transferId}`)."
  @spec get_transfer(transfer_id()) :: {:ok, map()} | {:error, term()}
  def get_transfer(transfer_id), do: request(:get, "/transfers/#{transfer_id}")

  @doc "Cancels a transfer (`PUT /transfers/{transferId}/cancel`)."
  @spec cancel_transfer(transfer_id()) :: {:ok, map()} | {:error, term()}
  def cancel_transfer(transfer_id) do
    request(:put, "/transfers/#{transfer_id}/cancel")
  end

  @doc """
  Funds a transfer from a balance
  (`POST /profiles/{profileId}/transfers/{transferId}/payments`).

  `type` defaults to `"BALANCE"`; bulk settlement accounts use
  `"TRUSTED_PRE_FUND_BULK"`.
  """
  @spec fund_transfer(profile_id(), transfer_id(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def fund_transfer(profile_id, transfer_id, type \\ "BALANCE") do
    request(:post, "/profiles/#{profile_id}/transfers/#{transfer_id}/payments",
      json: %{"type" => type}
    )
  end

  ## Rates

  @doc """
  Fetches exchange rates (`GET /rates`).

  Options: `:source`, `:target`, `:time` for one rate, or `:from`, `:to` and
  `:group` (`"day"`, `"hour"`, `"minute"`) for a history.
  """
  @spec rates(keyword()) :: {:ok, list()} | {:error, term()}
  def rates(opts \\ []) do
    request(:get, "/rates",
      params: [
        source: opts[:source],
        target: opts[:target],
        time: opts[:time],
        from: opts[:from],
        to: opts[:to],
        group: opts[:group]
      ]
    )
  end

  ## HTTP

  defp request(method, path, opts \\ []) do
    with {:ok, token} <- token() do
      req =
        Req.new(
          headers: [{"authorization", "Bearer #{token}"}, {"accept", "application/json"}],
          receive_timeout: @receive_timeout,
          retry: false,
          redirect: false
        )

      request_opts =
        [method: method, url: base_url() <> path]
        |> put_opt(:params, prune(opts[:params]))
        |> put_opt(:json, opts[:json])

      case Req.request(req, request_opts) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %Req.Response{status: status, body: body}} ->
          Logger.warning("Wise API answered #{status} for #{method} #{path}")
          {:error, {:wise, status, error_message(body)}}

        {:error, reason} ->
          {:error, {:wise, :transport, reason}}
      end
    end
  end

  defp put_opt(opts, _key, nil), do: opts
  defp put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp prune(nil), do: nil
  defp prune(params), do: Enum.reject(params, fn {_key, value} -> is_nil(value) end)

  defp token do
    case Application.get_env(:finance, :wise, [])[:api_token] do
      token when is_binary(token) and token != "" -> {:ok, token}
      _missing -> {:error, :missing_token}
    end
  end

  defp base_url do
    (Application.get_env(:finance, :wise, [])[:base_url] || @default_base_url)
    |> String.trim_trailing("/")
  end

  defp error_message(%{"errors" => errors}) when is_list(errors) do
    errors
    |> Enum.map(fn
      %{"message" => message} -> message
      other -> inspect(other, limit: 5, printable_limit: 200)
    end)
    |> Enum.join("; ")
  end

  defp error_message(%{"error" => error}) when is_binary(error), do: error
  defp error_message(body) when is_binary(body), do: String.slice(body, 0, 200)
  defp error_message(body), do: inspect(body, limit: 10, printable_limit: 200)

  defp required_param(opts, key) do
    case Keyword.get(opts, key) do
      value when value in [nil, ""] -> {:error, {:missing_param, key}}
      value -> {:ok, value}
    end
  end

  defp iso8601(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp iso8601(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp iso8601(%Date{} = value), do: Date.to_iso8601(value)
  defp iso8601(value) when is_binary(value), do: value
end
