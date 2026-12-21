defmodule Finance.Banking.HanseaticClient do
  @moduledoc """
  Hanseatic Bank account sync through the public web app.

  The Hanseatic Bank has no FinTS/HBCI server. This client automates the
  login of `meine.hanseaticbank.de` and reads the accounts through the same
  endpoints the Nuxt frontend uses:

    1. `POST /token` with the ten-digit login id and password returns either
       an access token or an `id_token` that starts a strong customer
       authentication (Secure App push, SMS or e-mail code).
    2. The SCA is polled through `openScaBroker/1.0` (app approval) or
       completed by posting the one-time code to `/token` (SMS/e-mail).
    3. `customerinfo/1.0` lists the accounts (credit card, overnight, savings,
       loan, …, every list in its `accounts` block); `transaction/1.0` and
       `account/1.0` provide the bookings.

  The endpoints and field names are undocumented and can change at any time.
  Credentials are only kept in the returned session and never logged.

  Configuration (`config :finance, :hanseatic`):

      base_url      # defaults to https://connecthb.hanseaticbank.de
      basic_auth    # public client credentials of the web frontend
      client_id     # open-API client id used for the SCA status calls
      client_secret # open-API client secret
      user_agent    # browser UA the web frontend identifies with
  """

  @behaviour Finance.Depots.BrokerageSource

  require Logger

  @default_base_url "https://connecthb.hanseaticbank.de"
  @default_user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36"

  # Public credentials that the "Meine Hanseatic Bank" frontend ships to every
  # browser. They identify the web app, not the customer, and can be overridden.
  @default_basic_auth "Basic bTZLVnV4ZVhoY1FYV0RHNWM5VWNDYVo1QnA0YTo0alhIUWRxMGhqdG9ibUNWZW11NlFWcGliX3dh"
  @default_client_id "5bnQTsZSz_IixlE0YqX4CrVCjPca"
  @default_client_secret "cNLo9jjW9kpDkcf3VRnfmRXmXFoa"

  @open_sca_path "/openScaBroker/1.0"
  @customer_path "/customerinfo/1.0"
  @transaction_path "/transaction/1.0"
  @account_path "/account/1.0"

  @receive_timeout 30_000
  @max_pages 10

  @impl true
  def login(login_id, password) when is_binary(login_id) and is_binary(password) do
    login_id = String.trim(login_id)

    with {:ok, response} <-
           request(:post, "/token",
             form: [
               grant_type: "hbSCACustomPassword",
               loginId: login_id,
               password: password
             ],
             auth: :basic,
             device_token: device_token(login_id)
           ),
         :ok <- ensure_token_ok(response) do
      handle_login_response(response.body, login_id, password)
    end
  end

  @impl true
  def fetch(session, code, :accounts) do
    with {:ok, session} <- authenticate(session, code),
         {:ok, accounts} <- fetch_accounts(session),
         {:ok, accounts} <- fetch_transactions(session, accounts) do
      {:ok, %{ledger: ledger(accounts)}}
    end
  end

  ## Login / SCA

  defp handle_login_response(%{"access_token" => token}, login_id, _password)
       when is_binary(token) do
    {:ok, %{login_id: login_id, access_token: token}}
  end

  defp handle_login_response(%{"id_token" => id_token}, login_id, password)
       when is_binary(id_token) do
    with {:ok, payload} <- decode_jwt(id_token),
         {:ok, sca_id} <- fetch_sca_id(payload),
         {:ok, sca_type} <- fetch_sca_type(payload) do
      {:ok,
       %{
         login_id: login_id,
         password: password,
         device_token: device_token(login_id),
         sca_id: sca_id,
         sca_type: sca_type
       }}
    end
  end

  defp handle_login_response(_body, _login_id, _password),
    do: {:error, {:hanseatic, :token, :unexpected_response}}

  defp fetch_sca_id(payload) do
    case payload["sca_id"] do
      id when is_binary(id) and id != "" -> {:ok, id}
      _ -> {:error, {:hanseatic, :sca, :missing_id}}
    end
  end

  defp fetch_sca_type(payload) do
    type = payload["sca_type"]

    if is_binary(type) and type != "" do
      {:ok, String.downcase(type)}
    else
      {:error, {:hanseatic, :sca, :missing_type}}
    end
  end

  defp authenticate(%{access_token: token} = session, _code) when is_binary(token),
    do: {:ok, session}

  defp authenticate(%{sca_type: type} = session, code) when type in ["sms", "email"] do
    if blank?(code) do
      {:error, {:hanseatic, :sca, :code_required}}
    else
      token_on_sca(session, code)
    end
  end

  defp authenticate(%{sca_type: "app"} = session, _code), do: poll_sca(session)

  defp authenticate(_session, _code), do: {:error, {:hanseatic, :sca, :unsupported}}

  defp token_on_sca(session, code) do
    with {:ok, response} <-
           request(:post, "/token",
             form: [
               grant_type: "hbSCACustomPassword",
               loginId: session.login_id,
               otp: code,
               scaId: session.sca_id
             ],
             auth: :basic
           ),
         :ok <- ensure_token_ok(response),
         {:ok, token} <- access_token(response.body) do
      {:ok, Map.merge(session, %{access_token: token, password: nil})}
    end
  end

  defp poll_sca(session) do
    with {:ok, open_token} <- open_api_token(session),
         {:ok, response} <-
           request(
             :get,
             "#{@open_sca_path}/customer/#{session.login_id}/status/#{session.sca_id}",
             auth: {:bearer, open_token}
           ) do
      handle_sca_status(response.body, session)
    end
  end

  defp handle_sca_status(body, session) do
    case String.downcase(to_string(body["status"])) do
      "complete" ->
        device_token = get_in(body, ["resultData", "DEVICETOKEN"]) || session.device_token
        token_with_device(session, device_token)

      status when status in ["pending", "accepted", "open"] ->
        # The LiveView keeps the session and asks the user to confirm in the
        # Secure App, then retries. No blocking poll here.
        {:error, {:approval_pending, session}}

      "canceled" ->
        {:error, {:hanseatic, :sca, :canceled}}

      "failed" ->
        {:error, {:hanseatic, :sca, :failed}}

      "timeout" ->
        {:error, {:hanseatic, :sca, :timeout}}

      "locked" ->
        {:error, {:hanseatic, :sca, :locked}}

      status ->
        {:error, {:hanseatic, :sca, status}}
    end
  end

  defp token_with_device(session, device_token) do
    with {:ok, response} <-
           request(:post, "/token",
             form: [
               grant_type: "hbSCACustomPassword",
               loginId: session.login_id,
               password: session.password
             ],
             auth: :basic,
             device_token: device_token
           ),
         :ok <- ensure_token_ok(response),
         {:ok, token} <- access_token(response.body) do
      {:ok, Map.merge(session, %{access_token: token, password: nil, device_token: device_token})}
    end
  end

  defp open_api_token(_session) do
    with {:ok, response} <-
           request(:post, "/token",
             form: [
               grant_type: "client_credentials",
               client_id: client_id(),
               client_secret: client_secret()
             ],
             auth: :none
           ),
         :ok <- ensure_token_ok(response),
         {:ok, token} <- access_token(response.body) do
      {:ok, token}
    end
  end

  ## Data

  defp fetch_accounts(session) do
    with {:ok, _init} <-
           request(:post, "#{@customer_path}/initCustomer",
             json: %{"initiator" => "MHB", "language" => "de"},
             auth: {:bearer, session.access_token}
           ),
         {:ok, response} <-
           request(:get, "#{@customer_path}/customerData?skipCache=false",
             auth: {:bearer, session.access_token}
           ) do
      accounts = get_in(response.body, ["accounts"])

      case is_map(accounts) && accounts_list(accounts) do
        false ->
          {:error, {:hanseatic, :customer_data, :unexpected_response}}

        # An empty result would end the sync without any account and without
        # an error; name the lists the bank sent (no account data) instead.
        [] ->
          {:error,
           {:hanseatic, :customer_data, {:no_accounts, accounts |> Map.keys() |> Enum.sort()}}}

        list ->
          {:ok, list}
      end
    end
  end

  # The field names are undocumented, so every list in `accounts` is read
  # (`creditAccounts`, `overnightAccounts`, … and whatever else the bank
  # sends) instead of a fixed set that silently drops unknown ones.
  defp accounts_list(accounts) do
    accounts
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn
      {_key, list} when is_list(list) -> list
      {_key, _value} -> []
    end)
    |> Enum.filter(&is_map/1)
    |> Enum.uniq_by(&account_key/1)
  end

  defp account_key(account), do: account["accountNumber"] || account["iban"]

  defp fetch_transactions(session, accounts) do
    Enum.reduce_while(accounts, {:ok, []}, fn account, {:ok, acc} ->
      case account_with_transactions(session, account) do
        {:ok, account} -> {:cont, {:ok, [account | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, accounts} -> {:ok, Enum.reverse(accounts)}
      error -> error
    end
  end

  defp account_with_transactions(session, account) do
    with {:ok, transactions} <- transactions(session, account),
         {:ok, balance} <- balance(session, account) do
      log_account_shape(account, transactions)
      {:ok, Map.merge(account, %{"transactions" => transactions, "saldo" => balance})}
    end
  end

  # The customer data is undocumented. To see how the bank describes an
  # account, log its shape: field names, the flags that pick the transaction
  # source, the source used and the number of bookings. No amounts, numbers
  # or names are logged.
  defp log_account_shape(account, transactions) do
    creditcard = account["creditcard"]

    Logger.info(
      "Hanseatic account shape: " <>
        inspect(%{
          fields: account |> Map.keys() |> Enum.sort(),
          product_type: account["productType"],
          worldline_flag: account["isWorldlineAccount"],
          creditcard_fields: if(is_map(creditcard), do: creditcard |> Map.keys() |> Enum.sort()),
          creditcard_status: is_map(creditcard) && creditcard["status"],
          saldo_present: Map.has_key?(account, "saldo"),
          saldo_shape: value_shape(account["saldo"]),
          transaction_shape: transactions |> List.first() |> value_shape(),
          source: transaction_source(account),
          transactions: length(transactions)
        })
    )
  end

  defp log_response_shape(source, body) do
    nested =
      for {key, value} <- body, is_map(value), into: %{} do
        {key, value |> Map.keys() |> Enum.sort()}
      end

    Logger.info(
      "Hanseatic #{source} transactions response: " <>
        inspect(%{fields: body |> Map.keys() |> Enum.sort(), nested: nested})
    )
  end

  # Type of a value, and for maps the field names with the type of each
  # field, one level deep; never the value itself.
  defp value_shape(nil), do: nil

  defp value_shape(value) when is_map(value) do
    for {key, field} <- value, into: %{} do
      {key, if(is_map(field), do: field |> Map.keys() |> Enum.sort(), else: value_type(field))}
    end
  end

  defp value_shape(value), do: value_type(value)

  # Strings show their format, not their content: digits become 9 and
  # letters a (e.g. "9999-99-99" or "99.99.9999"); long texts only their type.
  defp value_type(value) when is_binary(value) and byte_size(value) <= 25 do
    value
    |> String.replace(~r/\d/, "9")
    |> String.replace(~r/\p{L}/u, "a")
  end

  defp value_type(value) when is_binary(value), do: :text
  defp value_type(value) when is_integer(value), do: :integer
  defp value_type(value) when is_float(value), do: :float
  defp value_type(value) when is_boolean(value), do: :boolean
  defp value_type(value) when is_list(value), do: :list
  defp value_type(nil), do: nil
  defp value_type(_value), do: :other

  defp transaction_source(account) do
    cond do
      worldline?(account) and present?(account["iban"]) -> :worldline
      present?(account["accountNumber"]) -> :standard
      true -> :none
    end
  end

  defp transactions(session, account) do
    cond do
      worldline?(account) and present?(account["iban"]) ->
        worldline_transactions(session, account["iban"])

      present?(account["accountNumber"]) ->
        standard_transactions(session, account["accountNumber"])

      true ->
        {:ok, []}
    end
  end

  defp standard_transactions(session, account_number) do
    collect_pages(1, [], fn page ->
      path =
        "#{@transaction_path}/transactionsEnriched/#{account_number}" <>
          "?page=#{page}&withReservations=true&withEnrichments=true"

      case request(:get, path, auth: {:bearer, session.access_token}) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          if page == 1, do: log_response_shape(:standard, body)
          {:ok, body["transactions"] || [], body["more"] == true}

        {:ok, %{status: status}} ->
          {:error, {:hanseatic, :transactions, status}}

        error ->
          error
      end
    end)
  end

  defp worldline_transactions(session, iban) do
    encoded = URI.encode(iban, &URI.char_unreserved?/1)

    collect_pages(0, [], fn page ->
      pending = if page == 0, do: "&withPending=true", else: ""

      path =
        "#{@account_path}/transactions/#{encoded}" <>
          "?initiator=MHB&page=#{page}#{pending}&withEnrichment=true"

      case request(:get, path, auth: {:bearer, session.access_token}) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          if page == 0, do: log_response_shape(:worldline, body)

          items =
            (get_in(body, ["pending", "items"]) || []) ++
              (get_in(body, ["booked", "items"]) || [])

          {:ok, items, get_in(body, ["booked", "more"]) == true}

        {:ok, %{status: status}} ->
          {:error, {:hanseatic, :transactions, status}}

        error ->
          error
      end
    end)
  end

  defp collect_pages(page, acc, _fetch_page) when page > @max_pages, do: {:ok, Enum.reverse(acc)}

  defp collect_pages(page, acc, fetch_page) do
    with {:ok, items, more} <- fetch_page.(page) do
      acc = Enum.reverse(items, acc)

      if more do
        collect_pages(page + 1, acc, fetch_page)
      else
        {:ok, Enum.reverse(acc)}
      end
    end
  end

  defp balance(session, account) do
    if worldline?(account) and present?(account["iban"]) do
      encoded = URI.encode(account["iban"], &URI.char_unreserved?/1)

      case request(:get, "#{@account_path}/balance/#{encoded}?initiator=MHB",
             auth: {:bearer, session.access_token}
           ) do
        {:ok, %{status: 200, body: body}} when is_map(body) ->
          {:ok, body["accountBalance"] || account["saldo"]}

        _ ->
          {:ok, account["saldo"]}
      end
    else
      {:ok, account["saldo"]}
    end
  end

  ## Mapping

  defp ledger(accounts) do
    %{
      "bank" => "hanseatic",
      "bank_name" => "Hanseatic Bank",
      "blz" => "20120700",
      "fetched_at" => DateTime.to_iso8601(DateTime.utc_now() |> DateTime.truncate(:second)),
      "accounts" => Enum.map(accounts, &ledger_account/1)
    }
  end

  defp ledger_account(account) do
    %{
      "kind" => if(credit_card?(account), do: "credit_card", else: "sepa"),
      "iban" => blank_to_nil(account["iban"]),
      "accountnumber" => account["accountNumber"],
      "currency" => "EUR",
      "type_label" => type_label(account),
      "balance" => %{
        "amount" => amount_string(account["saldo"]),
        "currency" => "EUR",
        "date" => Date.to_iso8601(Date.utc_today())
      },
      "transactions" => Enum.map(account["transactions"] || [], &ledger_transaction(account, &1))
    }
  end

  defp ledger_transaction(account, tx) do
    description = tx["description"]
    recipient = tx["recipientName"]
    booked = tx["booked"] != false
    transaction_date = tx["transactionDate"]
    booking_date = tx["bookingDate"] || transaction_date

    %{
      "external_id" => transaction_id(account, tx),
      "booking_date" => iso_date(booking_date),
      "value_date" => iso_date(transaction_date) || iso_date(booking_date),
      "status" => if(booked, do: "BOOK", else: "PDNG"),
      "payee" => recipient || description,
      "purpose" => description,
      "transaction_type" => tx["creditDebitKeyPhraseCompatible"],
      "iban" => tx["recipientIban"],
      "amount" => amount_string(tx["amount"]),
      "currency" => "EUR",
      "raw" => tx
    }
  end

  defp transaction_id(account, tx) do
    seed =
      [
        account["accountNumber"] || account["iban"],
        tx["transactionDate"],
        tx["amount"],
        tx["description"],
        tx["recipientName"],
        tx["creditDebitKeyPhraseCompatible"]
      ]
      |> Enum.map_join("|", &to_string/1)

    "hanseatic:" <>
      (:crypto.hash(:sha256, seed) |> Base.encode16(case: :lower) |> binary_part(0, 32))
  end

  defp credit_card?(account) do
    account["productType"] == "creditCard" or is_map(account["creditcard"])
  end

  defp worldline?(account) do
    account["isWorldlineAccount"] == true or
      get_in(account, ["creditcard", "status"]) == "lifecycle"
  end

  defp type_label(account) do
    account["productLabel"] || type_label_for(account["productType"])
  end

  defp type_label_for("creditCard"), do: "Kreditkarte"
  defp type_label_for("giro"), do: "Girokonto"
  defp type_label_for("saving"), do: "Sparkonto"
  defp type_label_for("fixedTermDeposit"), do: "Festgeld"
  defp type_label_for("overnight"), do: "Tagesgeld"
  defp type_label_for("credit"), do: "Kredit"
  defp type_label_for("loan"), do: "Darlehen"
  defp type_label_for("insurance"), do: "Versicherung"
  defp type_label_for(_type), do: "Konto"

  defp iso_date(nil), do: nil
  defp iso_date(%Date{} = date), do: Date.to_iso8601(date)

  defp iso_date(value) when is_binary(value) do
    value
    |> String.slice(0, 10)
    |> Date.from_iso8601()
    |> case do
      {:ok, date} -> Date.to_iso8601(date)
      _ -> nil
    end
  end

  defp iso_date(_value), do: nil

  defp amount_string(nil), do: "0.00"
  defp amount_string(%Decimal{} = amount), do: Decimal.to_string(amount)

  defp amount_string(amount) when is_integer(amount),
    do: amount |> Decimal.new() |> Decimal.to_string()

  defp amount_string(amount) when is_float(amount),
    do: :erlang.float_to_binary(amount, decimals: 2)

  defp amount_string(amount) when is_binary(amount), do: amount
  defp amount_string(_amount), do: "0.00"

  ## HTTP

  defp request(method, path, opts) do
    req =
      Req.new(
        base_url: base_url(),
        headers: request_headers(opts),
        receive_timeout: @receive_timeout,
        retry: false
      )

    request_opts = [method: method, url: path]
    request_opts = put_opt(request_opts, :form, opts[:form])
    request_opts = put_opt(request_opts, :json, opts[:json])

    case Req.request(req, request_opts) do
      {:ok, %Req.Response{status: status, body: body}} ->
        {:ok, %{status: status, body: normalize_body(body)}}

      {:error, reason} ->
        {:error, {:hanseatic, :http, reason}}
    end
  end

  defp put_opt(opts, _key, nil), do: opts
  defp put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp normalize_body(body) when is_map(body), do: body
  defp normalize_body(body) when is_list(body), do: %{"items" => body}

  defp normalize_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) -> decoded
      _ -> %{}
    end
  end

  defp normalize_body(_body), do: %{}

  defp request_headers(opts) do
    [
      {"user-agent", user_agent()},
      {"accept", "application/json"},
      {"accept-language", "de-DE,de;q=0.9,en-US;q=0.8,en;q=0.7"},
      {"origin", "https://meine.hanseaticbank.de"},
      {"referer", "https://meine.hanseaticbank.de/"}
    ]
    |> put_auth(opts[:auth])
    |> put_header("DEVICETOKEN", opts[:device_token])
  end

  defp put_auth(headers, :basic), do: [{"authorization", basic_auth()} | headers]
  defp put_auth(headers, {:bearer, token}), do: [{"authorization", "Bearer #{token}"} | headers]
  defp put_auth(headers, _auth), do: headers

  defp put_header(headers, _name, nil), do: headers
  defp put_header(headers, name, value), do: [{name, value} | headers]

  defp ensure_token_ok(%{status: status, body: body}) when status in 200..299 do
    if is_map(body) and (body["access_token"] || body["id_token"]) do
      :ok
    else
      {:error, {:hanseatic, :token, :unexpected_response}}
    end
  end

  defp ensure_token_ok(%{status: status, body: body}) do
    code = body["error_code"] || body["error"]

    case {status, token_error(code)} do
      {_, nil} -> {:error, {:hanseatic, :token, status}}
      {_, error} -> {:error, {:hanseatic, :token, error}}
    end
  end

  defp token_error(nil), do: nil
  defp token_error("HBAUTH400"), do: :invalid_credentials
  defp token_error("HBAUTH401"), do: :invalid_credentials
  defp token_error("HBAUTH423"), do: :account_locked
  defp token_error("HBAUTH412"), do: :account_locked
  defp token_error("HBSCA422"), do: :invalid_code
  defp token_error("HBSCA423"), do: :account_locked

  defp token_error(code) when is_binary(code) do
    cond do
      String.contains?(code, "Authorization Grant is invalid") -> :invalid_credentials
      true -> code
    end
  end

  defp token_error(_code), do: nil

  defp access_token(%{"access_token" => token}) when is_binary(token), do: {:ok, token}
  defp access_token(_body), do: {:error, {:hanseatic, :token, :missing_access_token}}

  defp decode_jwt(token) do
    with [_, payload, _] <- String.split(token, "."),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{} = decoded} <- Jason.decode(json) do
      {:ok, decoded}
    else
      _ -> {:error, {:hanseatic, :sca, :invalid_id_token}}
    end
  end

  defp device_token(login_id) do
    "devicetoken_" <> (:crypto.hash(:sha256, login_id) |> Base.encode16(case: :lower))
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

  defp present?(value), do: not blank?(value)
  defp blank_to_nil(value), do: if(blank?(value), do: nil, else: value)

  defp config, do: Application.get_env(:finance, :hanseatic, [])

  defp base_url, do: Keyword.get(config(), :base_url) || @default_base_url
  defp user_agent, do: Keyword.get(config(), :user_agent) || @default_user_agent
  defp client_id, do: Keyword.get(config(), :client_id) || @default_client_id
  defp client_secret, do: Keyword.get(config(), :client_secret) || @default_client_secret

  defp basic_auth do
    value = Keyword.get(config(), :basic_auth) || @default_basic_auth

    if String.starts_with?(value, "Basic ") do
      value
    else
      "Basic " <> value
    end
  end
end
