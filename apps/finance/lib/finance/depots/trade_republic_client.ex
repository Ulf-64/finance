defmodule Finance.Depots.TradeRepublicClient do
  @moduledoc """
  Trade Republic brokerage source.

  Trade Republic has no FinTS/HBCI interface. This client automates the
  public web login of `app.traderepublic.com` and reads the account through
  Trade Republic's subscription API:

    1. `POST /api/v2/auth/web/login` with phone number and PIN starts a login
       process and triggers the push notification in the Trade Republic app.
    2. `GET /api/v2/auth/web/login/processes/{id}` reports whether the login is
       still `PENDING`, needs an authenticator code, or is confirmed.
    3. After confirmation the session cookies are used for
       `GET /api/v2/auth/account` (cash and securities account numbers).
    4. Cash balance, portfolio, instrument details, quotes and the timeline are
       read over the WebSocket (`Finance.Depots.TradeRepublicSocket`).

  The flow is deliberately not verified against the live service: Trade
  Republic can change the undocumented endpoints at any time. Credentials and
  cookies are never logged.

  Configuration (`config :finance, :trade_republic`):

      base_url        # defaults to https://api.traderepublic.com
      ws_url          # defaults to wss://api.traderepublic.com
      web_app_version # X-TR-App-Version sent with the login calls
      user_agent      # browser UA the web frontend identifies with
      dump_dir        # when set, the accounts part writes sample timeline
                      # details there (see Finance.Depots.TradeRepublicDump)
  """

  @behaviour Finance.Depots.BrokerageSource

  alias Finance.Depots.TradeRepublicDump
  alias Finance.Depots.TradeRepublicSocket

  require Logger

  @default_base_url "https://api.traderepublic.com"
  @default_ws_url "wss://api.traderepublic.com"
  @default_country_code "49"
  @default_web_app_version "2.2631.13"
  @default_user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36"
  @receive_timeout 30_000
  @max_timeline_pages 20
  @interest_event_types ~w(INTEREST_PAYOUT INTEREST_PAYOUT_CREATED)

  @login_errors %{
    "NUMBER_INVALID" => :invalid_phone_number,
    "INVALID_CREDENTIALS" => :invalid_credentials,
    "TOO_MANY_REQUESTS" => :rate_limited,
    "CLIENT_VERSION_OUTDATED" => :client_version_outdated,
    "PROCESS_GONE" => :process_gone,
    "ALREADY_PROCESSED" => :already_processed,
    "NOT_FOUND" => :process_not_found,
    "VALIDATION_CODE_INVALID" => :invalid_authenticator_code,
    "VALIDATION_CODE_ALREADY_USED" => :authenticator_code_used,
    "AUTHENTICATION_ERROR" => :authentication_error,
    "UNAUTHORIZED" => :authentication_error,
    "SESSION_EXPIRED" => :session_expired
  }

  @impl true
  def login(phone, pin) when is_binary(phone) and is_binary(pin) do
    body = %{"phoneNumber" => normalize_phone(phone), "pin" => pin}

    with {:ok, response} <- request(:post, "/api/v2/auth/web/login", json: body),
         :ok <- ensure_ok(response, :login),
         {:ok, process_id} <- process_id(response.body) do
      {process, cookies} = read_process(process_id, response.cookies)

      {:ok,
       %{
         process_id: process_id,
         required_action: process["requiredAction"],
         expires_at: process["expiresAt"],
         cookies: cookies
       }}
    end
  end

  @impl true
  def fetch(%{} = session, code, part) when part in [:accounts, :depots] do
    with :ok <- verify_authenticator(session, code),
         {:ok, session} <- await_confirmation(session),
         {:ok, session} <- refresh_session(session),
         {:ok, settings} <- get_json("/api/v2/auth/account", session.cookies) do
      load(session, settings, part)
    end
  end

  ## Login process

  defp verify_authenticator(%{required_action: "AUTHENTICATOR_VERIFICATION"}, code)
       when code in [nil, ""] do
    {:error, {:trade_republic, :authenticator, :code_required}}
  end

  defp verify_authenticator(%{required_action: "AUTHENTICATOR_VERIFICATION"} = session, code) do
    with {:ok, response} <-
           request(
             :post,
             "/api/v2/auth/web/login/processes/#{session.process_id}/authenticator-verification",
             json: %{"code" => code},
             cookies: session.cookies
           ),
         :ok <- ensure_ok(response, :authenticator) do
      :ok
    end
  end

  defp verify_authenticator(_session, _code), do: :ok

  defp await_confirmation(session) do
    case get_json("/api/v2/auth/web/login/processes/#{session.process_id}", session.cookies) do
      {:ok, response} ->
        session = %{session | cookies: response.cookies}

        case response.body["status"] do
          status when status in ["CONFIRMED", "COMPLETED"] ->
            {:ok, session}

          "PENDING" ->
            # The LiveView keeps the session and asks the user to retry after
            # confirming the push in the app. No blocking poll here.
            {:error, {:approval_pending, session}}

          status ->
            {:error, {:trade_republic, :login_status, status}}
        end

      {:error, _} = error ->
        error
    end
  end

  defp read_process(process_id, cookies) do
    case get_json("/api/v2/auth/web/login/processes/#{process_id}", cookies) do
      {:ok, response} -> {response.body, response.cookies}
      {:error, _} -> {%{}, cookies}
    end
  end

  # The confirmed login hands out a fresh set of session cookies
  # (tr_session, tr_claims, ...). The web client exchanges them via the v1
  # session endpoint before any data request; skipping this yields
  # AUTHENTICATION_ERROR on /api/v2/auth/account.
  defp refresh_session(session) do
    case get_json("/api/v1/auth/web/session", session.cookies) do
      {:ok, response} -> {:ok, %{session | cookies: response.cookies}}
      {:error, _} = error -> error
    end
  end

  ## Data

  defp load(session, settings, part) do
    Logger.info("Trade Republic: connecting websocket")

    with {:ok, socket} <-
           socket_module().connect(ws_url(), session.cookies, headers: websocket_headers()) do
      Logger.info("Trade Republic: websocket connected")

      # Every step hands the updated socket to the next one; it carries the
      # decoder buffer of partially received frames.
      try do
        case load_part(socket, settings.body, part) do
          {:ok, result, _socket} ->
            {:ok, result}

          {:error, reason, _socket} ->
            Logger.warning("Trade Republic: data fetch failed: #{inspect(reason)}")
            {:error, reason}
        end
      after
        # Closing only needs the underlying connection, which every socket
        # struct of this session shares.
        socket_module().close(socket)
      end
    end
  end

  # The account numbers are needed for both parts: the cash account number
  # names the ledger account, the securities account number targets the
  # portfolio subscription and identifies the depot.
  defp load_part(socket, settings, :accounts) do
    Logger.info("Trade Republic: reading cash account")

    with {:ok, [cash], socket} <- subscribe(socket, [%{"type" => "cash"}]),
         {:ok, accounts, socket} <- load_accounts(socket, settings),
         Logger.info("Trade Republic: reading timeline"),
         {:ok, events, socket} <- timeline(socket) do
      socket = maybe_dump_details(socket, events, Keyword.get(config(), :dump_dir))
      {incomes, socket} = capital_incomes(socket, events)

      {:ok,
       %{
         ledger: build_ledger(accounts, cash, events),
         incomes: %{depot: depot_ids(accounts), items: incomes}
       }, socket}
    end
  end

  defp load_part(socket, settings, :depots) do
    with {:ok, accounts, socket} <- load_accounts(socket, settings),
         Logger.info("Trade Republic: reading portfolio"),
         {:ok, positions, socket} <- load_portfolio(socket, accounts),
         {:ok, positions, socket} <- enrich(socket, positions) do
      {:ok, %{depots: [build_depot(accounts, positions)]}, socket}
    end
  end

  defp websocket_headers do
    [
      {"origin", "https://app.traderepublic.com"},
      {"user-agent", user_agent()}
    ]
  end

  # Account discovery mirrors the web client: `/api/v2/auth/account` carries
  # the securities account number and the cash account IBAN, while
  # `accountPairs` is authoritative for multi-account users. Portfolio
  # subscriptions must target the correct securities account, otherwise
  # Trade Republic silently never answers.
  defp load_accounts(socket, settings) do
    fallback = %{
      securities: settings["securitiesAccountNumber"],
      cash_number:
        settings["cashAccountNumber"] || settings["securitiesAccountNumber"] ||
          "TR-Verrechnungskonto",
      iban: get_in(settings, ["cashAccount", "iban"])
    }

    case subscribe(socket, [%{"type" => "accountPairs"}], 8_000) do
      {:ok, [%{"accounts" => accounts}], socket} when is_list(accounts) and accounts != [] ->
        pair = Enum.find(accounts, &(&1["productType"] == "DEFAULT")) || List.first(accounts)
        pair = pair || %{}

        Logger.info(
          "Trade Republic: accounts from accountPairs (securities account #{present?(pair["securitiesAccountNumber"])})"
        )

        {:ok,
         %{
           securities: pair["securitiesAccountNumber"] || fallback.securities,
           cash_number: pair["cashAccountNumber"] || fallback.cash_number,
           iban: fallback.iban
         }, socket}

      {_status, _value, socket} ->
        Logger.info(
          "Trade Republic: accountPairs unavailable, using settings (securities account #{present?(fallback.securities)})"
        )

        {:ok, fallback, socket}
    end
  end

  defp present?(nil), do: "missing"
  defp present?(_value), do: "present"

  # `compactPortfolio` is the flat replacement for the removed `portfolio`
  # topic; some accounts return an empty list there and only populate
  # `compactPortfolioByType`. Try both, without letting one missing answer
  # first eat the full subscription timeout.
  defp load_portfolio(socket, accounts) do
    case subscribe(socket, [%{"type" => "compactPortfolio"}], 10_000) do
      {:ok, [portfolio], socket} ->
        case portfolio_positions(portfolio) do
          [] -> load_categorized_portfolio(socket, accounts.securities)
          positions -> {:ok, positions, socket}
        end

      {:error, _reason, socket} ->
        load_categorized_portfolio(socket, accounts.securities)
    end
  end

  defp load_categorized_portfolio(socket, nil) do
    subscribe_categorized_portfolio(socket, %{"type" => "compactPortfolioByType"})
  end

  defp load_categorized_portfolio(socket, securities_account) do
    subscription = %{
      "type" => "compactPortfolioByType",
      "secAccNo" => to_string(securities_account)
    }

    case subscribe_categorized_portfolio(socket, subscription) do
      {:ok, positions, _socket} = result when positions != [] ->
        result

      {_status, _value, socket} ->
        # Single-account users get the default account without secAccNo, and
        # a stale number is ignored without an answer; retry unqualified.
        subscribe_categorized_portfolio(socket, %{"type" => "compactPortfolioByType"})
    end
  end

  defp subscribe_categorized_portfolio(socket, subscription) do
    case subscribe(socket, [subscription], 10_000) do
      {:ok, [portfolio], socket} -> {:ok, portfolio_positions(portfolio), socket}
      {:error, _reason, _socket} = error -> error
    end
  end

  defp portfolio_positions(%{"categories" => categories}) when is_list(categories) do
    Enum.flat_map(categories, fn category -> category["positions"] || [] end)
  end

  defp portfolio_positions(%{"positions" => positions}) when is_list(positions), do: positions
  defp portfolio_positions(positions) when is_list(positions), do: positions
  defp portfolio_positions(_), do: []

  defp enrich(socket, positions) do
    with_isin = Enum.filter(positions, &(instrument_id(&1) != nil))
    isins = with_isin |> Enum.map(&instrument_id/1) |> Enum.uniq()

    Logger.info("Trade Republic: reading #{length(isins)} instrument details")

    case subscribe(socket, Enum.map(isins, &%{"type" => "instrument", "id" => &1})) do
      {:ok, details, socket} ->
        details_by_isin = isins |> Enum.zip(details) |> Map.new()

        ticker_subscriptions =
          for isin <- isins,
              exchange = exchange_id(details_by_isin[isin]),
              exchange != nil,
              do: {isin, %{"type" => "ticker", "id" => "#{isin}.#{exchange}"}}

        Logger.info("Trade Republic: reading #{length(ticker_subscriptions)} quotes")

        {tickers, socket} =
          case subscribe(socket, Enum.map(ticker_subscriptions, &elem(&1, 1))) do
            {:ok, responses, socket} ->
              tickers =
                ticker_subscriptions
                |> Enum.map(&elem(&1, 0))
                |> Enum.zip(responses)
                |> Map.new()

              {tickers, socket}

            {:error, _reason, socket} ->
              {%{}, socket}
          end

        {:ok,
         Enum.map(with_isin, fn position ->
           isin = instrument_id(position)

           Map.merge(position, %{"instrument" => details_by_isin[isin], "ticker" => tickers[isin]})
         end), socket}

      {:error, _reason, _socket} = error ->
        error
    end
  end

  defp subscribe(socket, []), do: {:ok, [], socket}

  defp subscribe(socket, subscriptions),
    do: socket_module().subscribe(socket, subscriptions)

  defp subscribe(socket, subscriptions, timeout),
    do: socket_module().subscribe(socket, subscriptions, timeout)

  defp timeline(socket) do
    with {:ok, transactions, socket} <-
           timeline_pages(socket, "timelineTransactions", nil, 0, []),
         {:ok, activities, socket} <- timeline_pages(socket, "timelineActivityLog", nil, 0, []) do
      {:ok, dedupe_by_id(transactions ++ activities), socket}
    end
  end

  defp timeline_pages(socket, _type, _after, page, acc) when page >= @max_timeline_pages,
    do: {:ok, acc, socket}

  defp timeline_pages(socket, type, after_cursor, page, acc) do
    Logger.info("Trade Republic: reading #{type} page #{page + 1}")

    subscription =
      %{"type" => type}
      |> then(fn subscription ->
        if after_cursor, do: Map.put(subscription, "after", after_cursor), else: subscription
      end)

    case subscribe(socket, [subscription]) do
      {:ok, [response], socket} ->
        items = response["items"] || []
        next = get_in(response, ["cursors", "after"])

        cond do
          next in [nil, ""] or next == after_cursor ->
            {:ok, acc ++ items, socket}

          true ->
            timeline_pages(socket, type, next, page + 1, acc ++ items)
        end

      {:ok, _responses, socket} ->
        {:ok, acc, socket}

      {:error, _reason, _socket} = error ->
        error
    end
  end

  # Debug aid for the trade import: the detail payloads are not part of the
  # sync, so failures are recorded in the file and never abort the sync.
  defp maybe_dump_details(socket, _events, dir) when dir in [nil, ""], do: socket

  defp maybe_dump_details(socket, events, dir) do
    samples = TradeRepublicDump.sample(events)
    Logger.info("Trade Republic: reading #{length(samples)} timeline details for the dump")

    {samples, socket} =
      Enum.map_reduce(samples, socket, fn event, socket ->
        case subscribe(socket, [%{"type" => "timelineDetailV2", "id" => event["id"]}], 10_000) do
          {:ok, [detail], socket} -> {{event, detail}, socket}
          {:ok, other, socket} -> {{event, {:error, {:unexpected, other}}}, socket}
          {:error, reason, socket} -> {{event, {:error, reason}}, socket}
        end
      end)

    TradeRepublicDump.write(dir, events, samples)
    socket
  end

  defp dedupe_by_id(events) do
    events
    |> Enum.reduce({MapSet.new(), []}, fn event, {seen, acc} ->
      id = event["id"]

      if id == nil or MapSet.member?(seen, id) do
        {seen, acc}
      else
        {MapSet.put(seen, id), [event | acc]}
      end
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  ## Mapping

  defp build_ledger(accounts, cash, events) do
    account_number = accounts.cash_number || accounts.securities || "TR-Verrechnungskonto"

    %{
      "bank" => "Trade Republic",
      "bank_name" => "Trade Republic",
      "blz" => "10012345",
      "fetched_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "accounts" => [
        %{
          "kind" => "sepa",
          "iban" => accounts.iban,
          "accountnumber" => account_number,
          "currency" => "EUR",
          "type_label" => "Verrechnungskonto",
          "balance" => %{
            "amount" => Decimal.to_string(cash_amount(cash), :normal),
            "currency" => "EUR",
            "date" => Date.to_iso8601(Date.utc_today()),
            "status" => "C"
          },
          "transactions" => map_transactions(events)
        }
      ]
    }
  end

  defp build_depot(accounts, positions) do
    positions =
      positions
      |> Enum.map(&map_position/1)
      |> Enum.reject(&(&1.quantity == nil or Decimal.compare(&1.quantity, 0) != :gt))

    Map.put(depot_ids(accounts), :positions, positions)
  end

  # The depot the cash account belongs to; interest is paid by the same bank,
  # so it counts against that depot's Freistellungsauftrag.
  defp depot_ids(accounts) do
    %{
      external_id: accounts.securities || "TR-Depot",
      display_id: accounts.securities || "Depot"
    }
  end

  ## Capital incomes

  # The timeline only carries the net payout; the withheld tax is in the
  # event's detail (checked against live payloads 2026-12-09). An event whose
  # detail cannot be read is skipped and picked up by the next sync.
  defp capital_incomes(socket, events) do
    events
    |> Enum.reject(&(&1["status"] == "canceled"))
    |> Enum.map_reduce(socket, fn event, socket ->
      net = event_amount(event)
      kind = income_kind(event)

      if is_nil(kind) or is_nil(net) or not Decimal.gt?(net, 0) do
        {nil, socket}
      else
        case subscribe(socket, [%{"type" => "timelineDetailV2", "id" => event["id"]}], 10_000) do
          {:ok, [detail], socket} ->
            {income(event, net, detail, kind), socket}

          {_status, _value, socket} ->
            Logger.warning("Trade Republic: income detail #{event["id"]} not readable")
            {nil, socket}
        end
      end
    end)
    |> then(fn {incomes, socket} -> {Enum.reject(incomes, &is_nil/1), socket} end)
  end

  # Interest is a payout event; dividends and fund distributions arrive as
  # credits whose title or subtitle names them.
  defp income_kind(event) do
    text = normalize_text("#{event["title"]} #{event["subtitle"]} #{event["eventType"]}")

    cond do
      event["eventType"] in @interest_event_types -> "interest"
      String.contains?(text, "ausschuettung") -> "distribution"
      String.contains?(text, "dividende") -> "dividend"
      true -> nil
    end
  end

  # Without a tax entry the gross amount is taken as the net payout and the
  # withheld tax stays unknown.
  defp income(event, net, detail, kind) do
    tax = withheld_tax(detail)

    %{
      kind: kind,
      isin: isin(event, detail),
      name: event["title"] || event["subtitle"] || kind_label(kind),
      received_on: booking_date(event["timestamp"]),
      gross_eur: if(tax, do: Decimal.add(net, tax), else: net),
      tax_withheld_eur: tax,
      source: "trade_republic",
      external_id: event["id"]
    }
  end

  defp kind_label("interest"), do: "Zinsen"
  defp kind_label("dividend"), do: "Dividende"
  defp kind_label("distribution"), do: "Ausschüttung"

  defp isin(event, detail) do
    event_isin(event["instrumentId"] || event["isin"]) ||
      isin_from_text("#{inspect(event)} #{inspect(detail)}")
  end

  defp event_isin(value) when is_binary(value) do
    if Regex.match?(~r/^[A-Z]{2}[A-Z0-9]{9}[0-9]$/, String.upcase(value)),
      do: String.upcase(value)
  end

  defp event_isin(_value), do: nil

  defp isin_from_text(text) do
    case Regex.run(~r/\b([A-Z]{2}[A-Z0-9]{9}[0-9])\b/, String.upcase(text)) do
      [_, isin] -> isin
      _other -> nil
    end
  end

  defp normalize_text(text) do
    text
    |> to_string()
    |> String.downcase()
    |> String.replace("ä", "ae")
    |> String.replace("ö", "oe")
    |> String.replace("ü", "ue")
    |> String.replace("ß", "ss")
  end

  # Two layouts are known: current payouts have a "Steuern" row opening a
  # modal whose "Steuern" table ends with "Summe"; older ones show the tax
  # directly as a "Steuern" row of the "Transaktion" table.
  defp withheld_tax(detail) do
    tables = tables(detail)

    row =
      case Enum.find(tables, &(&1["title"] == "Steuern")) do
        %{"data" => rows} ->
          Enum.find(rows, &(&1["title"] == "Summe"))

        nil ->
          tables
          |> Enum.flat_map(&(&1["data"] || []))
          |> Enum.find(&(&1["title"] == "Steuern" and is_binary(get_in(&1, ["detail", "text"]))))
      end

    row && parse_amount_text(get_in(row, ["detail", "text"]))
  end

  defp tables(%{"type" => "table", "data" => rows} = table) when is_list(rows),
    do: [table | Enum.flat_map(rows, &tables/1)]

  defp tables(value) when is_map(value), do: value |> Map.values() |> Enum.flat_map(&tables/1)
  defp tables(value) when is_list(value), do: Enum.flat_map(value, &tables/1)
  defp tables(_value), do: []

  defp cash_amount(cash) when is_list(cash) do
    entry = Enum.find(cash, &(&1["currencyId"] == "EUR")) || List.first(cash) || %{}
    to_decimal(entry["amount"]) || Decimal.new(0)
  end

  defp cash_amount(%{"cash" => cash}), do: cash_amount(cash)
  defp cash_amount(%{"amount" => amount}), do: to_decimal(amount) || Decimal.new(0)
  defp cash_amount(_), do: Decimal.new(0)

  defp map_position(position) do
    instrument = position["instrument"] || %{}
    isin = instrument_id(position)
    {price, currency} = price_and_currency(position["ticker"])

    %{
      name: instrument["shortName"] || instrument["name"] || isin || "Unbekannt",
      isin: isin,
      wkn: instrument["wkn"],
      type: instrument_type(instrument["typeId"]),
      quantity: to_decimal(position["netSize"]),
      current_price: price,
      currency: currency,
      price_updated_at: DateTime.utc_now() |> DateTime.truncate(:second),
      purchase_price: to_decimal(position["averageBuyIn"])
    }
  end

  defp price_and_currency(%{"last" => %{"price" => price} = last}) do
    {to_decimal(price), last["currencyId"] || "EUR"}
  end

  defp price_and_currency(_), do: {nil, "EUR"}

  defp instrument_type(nil), do: "Sonstiges"

  defp instrument_type(type) when is_binary(type) do
    case String.downcase(type) do
      "stock" -> "Aktie"
      "etf" -> "ETF"
      "fund" -> "Fonds"
      "bond" -> "Anleihe"
      "derivative" -> "Zertifikat"
      "crypto" -> "Krypto"
      _ -> "Sonstiges"
    end
  end

  defp instrument_type(_), do: "Sonstiges"

  defp map_transactions(events) do
    events
    |> Enum.reject(&(&1["status"] == "canceled"))
    |> Enum.flat_map(fn event ->
      case event_amount(event) do
        nil -> []
        amount -> if Decimal.equal?(amount, 0), do: [], else: [transaction(event, amount)]
      end
    end)
  end

  defp transaction(event, amount) do
    title = event["title"] || ""
    subtitle = event["subtitle"] || ""
    debit? = Decimal.negative?(amount)

    %{
      "external_id" => event["id"] || stable_id(event),
      "booking_date" => booking_date(event["timestamp"]),
      "value_date" => booking_date(event["timestamp"]),
      "amount" => Decimal.to_string(amount, :normal),
      "currency" => "EUR",
      "payee" => if(debit?, do: title),
      "payer" => if(debit?, do: nil, else: title),
      "purpose" => Enum.join(Enum.reject([title, subtitle], &(&1 == "")), " – "),
      "transaction_type" => if(subtitle == "", do: event["eventType"], else: subtitle),
      "status" => "BOOK",
      "raw" => event
    }
  end

  defp event_amount(event) do
    case event["amount"] do
      %{"value" => value} -> to_decimal(value) || detail_amount(event)
      value when is_number(value) -> to_decimal(value)
      value when is_binary(value) -> to_decimal(value)
      _ -> detail_amount(event)
    end
  end

  defp detail_amount(event) do
    sections = get_in(event, ["details", "sections"]) || []

    overview =
      Enum.find(sections, &(&1["title"] in ["Überblick", "Übersicht", "Overview"]))

    total =
      overview &&
        Enum.find(overview["data"] || [], &(&1["title"] == "Gesamt"))

    total && parse_amount_text(get_in(total, ["detail", "text"]))
  end

  defp booking_date(timestamp) when is_binary(timestamp) do
    case Date.from_iso8601(String.slice(timestamp, 0, 10)) do
      {:ok, date} -> Date.to_iso8601(date)
      _ -> Date.to_iso8601(Date.utc_today())
    end
  end

  defp booking_date(_), do: Date.to_iso8601(Date.utc_today())

  defp stable_id(event) do
    payload =
      [event["timestamp"], event["title"], event["subtitle"], inspect(event["amount"])]
      |> Enum.map_join("|", &to_string/1)

    "tr:" <> (:crypto.hash(:sha256, payload) |> Base.encode16(case: :lower))
  end

  ## Helpers

  defp instrument_id(position) when is_map(position),
    do: position["instrumentId"] || position["isin"]

  defp exchange_id(nil), do: nil

  defp exchange_id(instrument) do
    case instrument["exchangeIds"] do
      [exchange | _] when is_binary(exchange) -> exchange
      _ -> exchange_slug(instrument["exchanges"])
    end
  end

  defp exchange_slug([%{"slug" => slug} | _]) when is_binary(slug), do: slug
  defp exchange_slug(_), do: nil

  defp process_id(%{"processId" => process_id}) when is_binary(process_id), do: {:ok, process_id}
  defp process_id(_), do: {:error, {:trade_republic, :login, :missing_process_id}}

  @doc """
  Normalizes a phone number to the E.164 form Trade Republic expects.

  A number without a country code is treated as a German number:
  `0170 1234567` becomes `+491701234567`. `00` is accepted as the
  international prefix, and a trunk `0` after `+49`, `+43` or `+41` is
  removed.
  """
  def normalize_phone(phone) when is_binary(phone) do
    trimmed =
      phone
      |> String.trim()
      |> String.replace(~r/\(\s*0\s*\)/, "")

    digits = String.replace(trimmed, ~r/\D/, "")
    international? = String.starts_with?(trimmed, "+")

    cond do
      digits == "" ->
        ""

      international? ->
        "+" <> strip_trunk_prefix(digits)

      String.starts_with?(digits, "00") ->
        "+" <> String.replace_prefix(digits, "00", "")

      String.starts_with?(digits, "0") ->
        "+" <> @default_country_code <> String.replace_prefix(digits, "0", "")

      String.starts_with?(digits, @default_country_code) ->
        "+" <> digits

      true ->
        "+" <> @default_country_code <> digits
    end
  end

  defp strip_trunk_prefix("49" <> rest), do: "49" <> String.trim_leading(rest, "0")
  defp strip_trunk_prefix("43" <> rest), do: "43" <> String.trim_leading(rest, "0")
  defp strip_trunk_prefix("41" <> rest), do: "41" <> String.trim_leading(rest, "0")
  defp strip_trunk_prefix(digits), do: digits

  defp ensure_ok(%{status: status}, _stage) when status in 200..299, do: :ok

  defp ensure_ok(%{status: status, body: body}, stage) do
    {:error, {:trade_republic, stage, error_code(body) || status}}
  end

  defp error_code(%{"errors" => [%{"errorCode" => code} | _]}),
    do: Map.get(@login_errors, code, code)

  defp error_code(_), do: nil

  defp get_json(path, cookies) do
    case request(:get, path, cookies: cookies) do
      {:ok, response} ->
        case ensure_ok(response, :request) do
          :ok -> {:ok, response}
          {:error, _} = error -> error
        end

      {:error, _} = error ->
        error
    end
  end

  defp request(method, path, opts) do
    cookies = Keyword.get(opts, :cookies, %{})

    req =
      Req.new(
        base_url: base_url(),
        headers: headers(cookies),
        receive_timeout: @receive_timeout,
        retry: false
      )

    request_opts = [method: method, url: path]

    request_opts =
      case Keyword.get(opts, :json) do
        nil -> request_opts
        json -> Keyword.put(request_opts, :json, json)
      end

    case Req.request(req, request_opts) do
      {:ok, %{status: status, body: body} = response} ->
        {:ok, %{status: status, body: body, cookies: merge_cookies(cookies, response)}}

      {:error, reason} ->
        {:error, {:trade_republic, :http, reason}}
    end
  end

  defp headers(cookies) do
    base = [
      {"user-agent", user_agent()},
      {"accept", "application/json"},
      {"accept-language", "de"},
      {"origin", "https://app.traderepublic.com"},
      {"referer", "https://app.traderepublic.com/"},
      {"x-tr-app-version", web_app_version()},
      {"x-tr-platform", "web-pro"},
      {"x-tr-device-info", device_info()}
    ]

    case cookie_header(cookies) do
      nil -> base
      value -> [{"cookie", value} | base]
    end
  end

  defp cookie_header(cookies) when map_size(cookies) == 0, do: nil

  defp cookie_header(cookies) do
    cookies
    |> Enum.map(fn {name, value} -> "#{name}=#{value}" end)
    |> Enum.join("; ")
  end

  defp merge_cookies(cookies, response) do
    response
    |> Req.Response.get_header("set-cookie")
    |> Enum.reduce(cookies, fn header, acc ->
      case String.split(header, ";", parts: 2) do
        [pair | _] ->
          case String.split(pair, "=", parts: 2) do
            [name, value] -> Map.put(acc, String.trim(name), String.trim(value))
            _ -> acc
          end

        _ ->
          acc
      end
    end)
  end

  defp device_info do
    device = %{
      "stableDeviceId" => stable_device_id(),
      "model" => "Macintosh",
      "browser" => "Chrome",
      "browserVersion" => "146.0.0.0",
      "os" => "Mac OS",
      "osVersion" => "10.15.7",
      "timezone" => "Europe/Berlin",
      "timezoneOffset" => -60,
      "screen" => "1920x1080x24",
      "preferredLanguages" => ["de"],
      "numberOfCores" => System.schedulers_online()
    }

    device |> Jason.encode!() |> Base.encode64()
  end

  defp stable_device_id do
    seed = "#{:erlang.node()}|#{System.schedulers_online()}|finance"
    :crypto.hash(:sha512, seed) |> Base.encode16(case: :lower)
  end

  defp normalize_number(text) do
    cleaned = String.replace(text, ~r/[^0-9,.\-]/, "")
    commas = length(:binary.matches(cleaned, ","))
    dots = length(:binary.matches(cleaned, "."))

    cond do
      commas > 0 and dots > 0 ->
        if last_separator(cleaned, ",") > last_separator(cleaned, ".") do
          cleaned |> String.replace(".", "") |> String.replace(",", ".")
        else
          String.replace(cleaned, ",", "")
        end

      commas > 0 ->
        parts = String.split(cleaned, ",")

        if String.length(List.last(parts)) == 2 do
          {whole, [decimals]} = Enum.split(parts, -1)
          Enum.join(whole) <> "." <> decimals
        else
          Enum.join(parts)
        end

      dots > 0 ->
        parts = String.split(cleaned, ".")

        if String.length(List.last(parts)) == 3 do
          String.replace(cleaned, ".", "")
        else
          cleaned
        end

      true ->
        cleaned
    end
  end

  defp last_separator(text, separator) do
    text |> :binary.matches(separator) |> List.last() |> elem(0)
  end

  defp parse_amount_text(nil), do: nil

  defp parse_amount_text(text) when is_binary(text) do
    case Decimal.parse(normalize_number(text)) do
      {amount, _} -> amount
      :error -> nil
    end
  end

  defp to_decimal(nil), do: nil
  defp to_decimal(%Decimal{} = decimal), do: decimal
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, _} -> decimal
      :error -> nil
    end
  end

  defp to_decimal(_), do: nil

  defp config, do: Application.get_env(:finance, :trade_republic, [])

  defp base_url, do: Keyword.get(config(), :base_url) || @default_base_url
  defp ws_url, do: Keyword.get(config(), :ws_url) || @default_ws_url

  defp web_app_version,
    do: Keyword.get(config(), :web_app_version) || @default_web_app_version

  defp user_agent, do: Keyword.get(config(), :user_agent) || @default_user_agent

  defp socket_module,
    do: Keyword.get(config(), :socket_module) || TradeRepublicSocket
end
