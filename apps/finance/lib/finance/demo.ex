defmodule Finance.Demo do
  @moduledoc """
  Demo data for showing the app without exposing real finances.

  Creates a dedicated demo user (never touches any other user) with two
  accounts, 12 months of realistic German bookings, a depot with history,
  trades and capital incomes for the tax page, budgets, savings goals,
  contracts, rules and saved filters.

  Deterministic: the same seed produces the same numbers, so screenshots stay
  comparable. Used by `scripts/demo_data.exs` and, in demo mode, at startup
  (see `Finance.Demo.Seeder`).
  """

  import Ecto.Query

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.DepotValueSnapshot
  alias Finance.{CapitalIncomes, Depots, Repo, Savings, SavedFilters, Tax, Trades}
  alias Finance.Transaction
  alias Finance.Transactions

  @default_email "demo@finance.local"
  @default_password "demo-passwort-2026"

  @doc "Whether the app runs as a demo (`DEMO_MODE=true`)."
  def enabled?, do: Application.get_env(:finance, :demo_mode, false)

  @doc "Login of the demo user unless overridden."
  def default_email, do: @default_email
  def default_password, do: @default_password

  @doc """
  Seeds the demo user and returns a summary map.

  Options: `:email`, `:password`, `:months` (default 12) and `:reset` – without
  it an existing demo user raises instead of being replaced.
  """
  def seed!(opts \\ []) do
    email = Keyword.get(opts, :email, @default_email)
    password = Keyword.get(opts, :password, @default_password)
    months = Keyword.get(opts, :months, 12)
    reset? = Keyword.get(opts, :reset, false)

    # Deterministic output: same seed, same numbers.
    :rand.seed(:exsss, {2026, 11, 11})

    {:ok, result} =
      Repo.transaction(fn ->
        user = find_or_create_user!(email, password, reset?)
        scope = Scope.for_user(user)
        groups = groups_by_name(scope)

        {giro, tagesgeld} = create_accounts!(scope, months)
        bookings = create_bookings!(scope, giro, tagesgeld, groups, months)
        split_example!(scope, giro, groups, months)
        settle_balances!(giro, tagesgeld)

        depot = create_depot!(scope, months)
        create_tax_data!(scope, depot)
        create_savings_goals!(scope)
        create_contracts!(scope)
        create_rules!(scope, groups)
        create_filters!(scope, groups)
        set_budgets!(scope)

        summary(user, password, bookings, depot)
      end)

    result
  end

  ## User

  defp find_or_create_user!(email, password, reset?) do
    existing = Repo.get_by(Finance.Accounts.User, email: email)

    if existing do
      unless reset? do
        raise ArgumentError, """
        Der Demo-Benutzer #{email} existiert bereits.

        Erneut mit leerem Stand:
            mix run --no-start scripts/demo_data.exs --reset
        """
      end

      # Children before parents: transactions block account deletion (RESTRICT),
      # everything else cascades from the user.
      Repo.delete_all(from(t in Transaction, where: t.user_id == ^existing.id))
      Repo.delete_all(from(a in Account, where: a.user_id == ^existing.id))
      Repo.delete_all(from(d in Finance.Depot, where: d.user_id == ^existing.id))
      Repo.delete!(existing)
    end

    {:ok, user} =
      Finance.Accounts.register_user_with_password(%{email: email, password: password})

    user
  end

  defp groups_by_name(scope) do
    scope
    |> Transactions.list_groups()
    |> Map.new(&{&1.name, &1.id})
  end

  ## Accounts

  defp create_accounts!(scope, months) do
    start = first_month(months)

    giro =
      create_account!(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "bank" => "Demo Bank",
        "balance_date" => Date.add(start, -1)
      })

    tagesgeld =
      create_account!(scope, %{
        "name" => "Tagesgeld",
        "iban" => "DE02120300000000202051",
        "bank" => "Demo Bank",
        "balance_date" => Date.add(start, -1)
      })

    {giro, tagesgeld}
  end

  defp create_account!(scope, attrs) do
    {:ok, account} = Finance.Accounts.create_account(scope, Map.put(attrs, "balance", dec("0")))
    account
  end

  # The bank's balance is the anchor; the bookings are relative to it. Setting
  # the end balance means the UI shows a plausible number regardless of how the
  # generated bookings happen to net out.
  defp settle_balances!(giro, tagesgeld) do
    settle!(giro, dec("4250.00"))
    settle!(tagesgeld, dec("18500.00"))
  end

  defp settle!(account, target) do
    sum =
      Repo.all(from(t in Transaction, where: t.account_id == ^account.id, select: t.amount))
      |> Enum.reduce(dec("0"), &Decimal.add/2)

    {:ok, _} =
      Finance.Accounts.update_account(account, %{"balance" => Decimal.sub(target, sum)})
  end

  ## Bookings

  defp create_bookings!(scope, giro, tagesgeld, groups, months) do
    today = Date.utc_today()

    bookings =
      for offset <- 0..(months - 1),
          attrs <-
            month_bookings(
              giro,
              tagesgeld,
              groups,
              Date.shift(first_month(months), month: offset)
            ),
          do: attrs

    bookings =
      bookings
      |> Enum.reject(&(Date.compare(&1["booking_date"], today) == :gt))
      |> Enum.sort_by(& &1["booking_date"])

    Enum.map(bookings, fn attrs ->
      {:ok, transaction} = Transactions.create_transaction(scope, attrs)
      transaction
    end)
  end

  defp month_bookings(giro, tagesgeld, groups, month_start) do
    y = month_start.year
    m = month_start.month
    label = Finance.Money.month_label(month_start)

    recurring = [
      tx(
        giro,
        groups["Wohnen und Miete"],
        on(y, m, 1),
        -125_000,
        "Hausverwaltung Schmidt",
        "Miete Wohnung"
      ),
      tx(giro, groups["Transport"], on(y, m, 1), -4_900, "HVV", "Deutschlandticket"),
      tx(giro, groups["Freizeit"], on(y, m, 2), -3_490, "FitX", "Mitgliedschaft"),
      tx(giro, groups["Freizeit"], on(y, m, 3), -1_299, "Netflix", "Standard-Abo"),
      tx(giro, groups["Versorger"], on(y, m, 5), -8_900, "Stadtwerke München", "Abschlag Strom"),
      tx(giro, groups["Freizeit"], on(y, m, 7), -1_099, "Spotify", "Premium"),
      tx(giro, groups["Versorger"], on(y, m, 8), -3_999, "Telekom", "MagentaZuhause"),
      tx(giro, groups["Versorger"], on(y, m, 12), -1_999, "Telefónica", "Mobilfunk"),
      tx(
        giro,
        groups["Versicherung"],
        on(y, m, 15),
        -7_850,
        "HUK-COBURG",
        "Haftpflicht und Hausrat"
      ),
      tx(giro, groups["Einkommen"], on(y, m, 28), 385_000, "Demo AG", "Gehalt #{label}",
        transaction_type: "Gutschrift"
      ),
      tx(giro, nil, on(y, m, 21), -10_000, "Geldautomat", "Bargeldabhebung")
    ]

    groceries =
      for _ <- 1..Enum.random(4..5) do
        merchant = Enum.random(["REWE", "EDEKA", "ALDI SÜD", "Lidl", "Kaufland"])

        tx(
          giro,
          groups["Lebensmittel"],
          on(y, m, Enum.random(2..27)),
          rand(-9_500..-1_800),
          merchant,
          Enum.random(["Wocheneinkauf", "Lebensmittel", "Einkauf"])
        )
      end

    everyday = [
      tx(
        giro,
        groups["Gastronomie"],
        on(y, m, Enum.random(2..26)),
        rand(-750..-250),
        "Bäckerei Schmidt",
        "Frühstück"
      ),
      tx(
        giro,
        groups["Gastronomie"],
        on(y, m, Enum.random(2..26)),
        rand(-680..-240),
        "Ristorante Da Vinci",
        "Abendessen"
      ),
      tx(
        giro,
        groups["Transport"],
        on(y, m, Enum.random(2..26)),
        rand(-8_500..-4_500),
        Enum.random(["Shell", "Aral"]),
        "Tanken"
      ),
      tx(
        giro,
        groups["Shopping"],
        on(y, m, Enum.random(2..26)),
        rand(-9_000..-1_500),
        "Amazon",
        "Bestellung"
      ),
      tx(
        giro,
        groups["Gesundheit"],
        on(y, m, Enum.random(2..26)),
        rand(-2_800..-800),
        "dm-drogerie markt",
        "Drogerie"
      )
    ]

    seasonal =
      case m do
        3 ->
          [
            tx(giro, groups["Einkommen"], on(y, m, 18), 124_000, "Finanzamt", "Steuererstattung",
              transaction_type: "Gutschrift"
            )
          ]

        7 ->
          [
            tx(giro, groups["Freizeit"], on(y, m, 12), -65_000, "Booking.com", "Sommerurlaub",
              tags: ["urlaub"]
            ),
            tx(
              giro,
              groups["Transport"],
              on(y, m, 12),
              -22_000,
              "Lufthansa",
              "Flug nach Lissabon",
              tags: ["urlaub"]
            )
          ]

        12 ->
          [
            tx(giro, groups["Shopping"], on(y, m, 9), -12_000, "Amazon", "Weihnachtsgeschenke",
              tags: ["geschenk"]
            ),
            tx(giro, groups["Shopping"], on(y, m, 14), -4_500, "Thalia", "Bücher",
              tags: ["geschenk"]
            )
          ]

        _ ->
          []
      end

    extras =
      case rem(y * 12 + m, 11) do
        4 ->
          [
            tx(giro, groups["Auto"], on(y, m, 19), -38_000, "Werkstatt Meier", "Inspektion",
              tags: ["auto"]
            )
          ]

        8 ->
          [
            tx(giro, groups["Auto"], on(y, m, 19), -12_900, "TÜV Nord", "Hauptuntersuchung",
              tags: ["auto"]
            )
          ]

        6 ->
          [
            tx(giro, groups["Shopping"], on(y, m, 23), 3_990, "Amazon", "Retoure",
              transaction_type: "Gutschrift"
            )
          ]

        _ ->
          []
      end

    bank_fees =
      if m in [1, 4, 7, 10] do
        [tx(giro, groups["Bankgebühren"], on(y, m, 30), -490, "Demo Bank", "Kontoführung")]
      else
        []
      end

    interest =
      if m in [3, 6, 9, 12] do
        [tx(tagesgeld, groups["Einkommen"], on(y, m, 30), 1_250, "Demo Bank", "Zinsen")]
      else
        []
      end

    recurring ++ groceries ++ everyday ++ seasonal ++ extras ++ bank_fees ++ interest
  end

  # One split booking, so the split UI has something to show: a supermarket
  # receipt that is partly groceries and partly household goods.
  defp split_example!(scope, giro, groups, months) do
    month_start = Date.shift(first_month(months), month: max(months - 2, 0))
    y = month_start.year
    m = month_start.month

    attrs =
      tx(
        giro,
        groups["Lebensmittel"],
        on(y, m, 14),
        -8_745,
        "Kaufland",
        "Wocheneinkauf und Haushaltswaren"
      )

    {:ok, transaction} = Transactions.create_transaction(scope, attrs)

    # Two parts that use up the whole amount, so no remainder is left over.
    {:ok, remainder} =
      Transactions.split_transaction(transaction, %{
        "amount" => "61.20",
        "group_id" => groups["Lebensmittel"]
      })

    {:ok, nil} =
      Transactions.split_transaction(remainder, %{
        "amount" => "26.25",
        "group_id" => groups["Shopping"]
      })
  end

  ## Depot

  @holdings [
    %{
      "name" => "iShares Core MSCI World UCITS ETF",
      "isin" => "IE00B4L5Y983",
      "symbol" => "IWDA",
      "type" => "ETF",
      "quantity" => "120",
      "purchase_price" => "78.40",
      "currency" => "EUR",
      "current_price" => "92.35",
      "fx_rate_eur" => "1"
    },
    %{
      "name" => "Xtrackers MSCI Emerging Markets UCITS ETF",
      "isin" => "IE00BTJRMP35",
      "symbol" => "XMME",
      "type" => "ETF",
      "quantity" => "60",
      "purchase_price" => "41.10",
      "currency" => "EUR",
      "current_price" => "48.10",
      "fx_rate_eur" => "1"
    },
    %{
      "name" => "SAP SE",
      "isin" => "DE0007164600",
      "symbol" => "SAP",
      "type" => "Aktie",
      "quantity" => "15",
      "purchase_price" => "132.00",
      "currency" => "EUR",
      "current_price" => "186.40",
      "fx_rate_eur" => "1"
    },
    %{
      "name" => "Apple Inc.",
      "isin" => "US0378331005",
      "symbol" => "AAPL",
      "type" => "Aktie",
      "quantity" => "8",
      "purchase_price" => "164.00",
      "currency" => "USD",
      "current_price" => "218.50",
      "fx_rate_eur" => "0.9210"
    }
  ]

  defp create_depot!(scope, months) do
    {:ok, depot} = Depots.create_depot(scope, %{"name" => "ETF-Depot", "bank" => "Demo Bank"})
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    holdings =
      Enum.map(@holdings, fn attrs ->
        holding_attrs =
          attrs
          |> Map.new(fn
            {"quantity", v} -> {"quantity", dec(v)}
            {"purchase_price", v} -> {"purchase_price", dec(v)}
            {"current_price", v} -> {"current_price", dec(v)}
            {"fx_rate_eur", v} -> {"fx_rate_eur", dec(v)}
            {key, v} -> {key, v}
          end)
          |> Map.put("price_updated_at", now)

        {:ok, holding} = Depots.create_holding(depot, holding_attrs)
        holding
      end)

    total_cents = Enum.reduce(holdings, 0, &(&2 + holding_cents(&1)))
    seed_history!(depot, total_cents, months)

    depot
  end

  defp holding_cents(holding) do
    holding.quantity
    |> Decimal.mult(holding.current_price)
    |> Decimal.mult(holding.fx_rate_eur)
    |> Decimal.round(2)
    |> Decimal.mult(100)
    |> Decimal.to_integer()
  end

  # The portfolio curve carries the last value forward, so a monthly point is
  # enough. Values are derived from the current total, walking backwards with a
  # little noise.
  defp seed_history!(depot, total_cents, months) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    start = first_month(months)

    rows =
      for offset <- 0..(months - 1) do
        # Discount today's total by 0.9 % per month back, so the newest
        # monthly point lands just below today's value and the curve rises
        # into today instead of jumping up on the last day.
        growth = :math.pow(1.009, offset - months)
        noise = 1 + (:rand.uniform() - 0.5) * 0.03
        value_cents = round(total_cents * growth * noise)

        %{
          depot_id: depot.id,
          date: Date.shift(start, month: offset),
          value_eur: money(value_cents),
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all(DepotValueSnapshot, rows,
      on_conflict: :nothing,
      conflict_target: [:depot_id, :date]
    )

    Depots.record_snapshot(depot)
  end

  ## Tax

  # Buys before this year and sales this year, so the tax page has a realized
  # result in both loss pots. The buys cover the current holdings completely,
  # so no sale falls back on an estimated opening lot. Bayer is sold out.
  @trades [
    {"IE00B4L5Y983", "iShares Core MSCI World UCITS ETF", "fund", "buy", "170", "70.20", "EUR",
     "1", -2, 0},
    {"IE00BTJRMP35", "Xtrackers MSCI Emerging Markets UCITS ETF", "fund", "buy", "60", "41.10",
     "EUR", "1", -2, 0},
    {"DE0007164600", "SAP SE", "share", "buy", "25", "132.00", "EUR", "1", -1, 0},
    {"US0378331005", "Apple Inc.", "share", "buy", "8", "164.00", "USD", "0.9120", -1, 0},
    {"DE000BAY0017", "Bayer AG", "share", "buy", "40", "38.50", "EUR", "1", -1, 0},
    {"DE000BAY0017", "Bayer AG", "share", "sell", "40", "33.20", "EUR", "1", 0, 200},
    {"DE0007164600", "SAP SE", "share", "sell", "10", "178.60", "EUR", "1", 0, 120},
    {"IE00B4L5Y983", "iShares Core MSCI World UCITS ETF", "fund", "sell", "50", "89.80", "EUR",
     "1", 0, 45}
  ]

  defp create_tax_data!(scope, depot) do
    {:ok, depot} =
      depot
      |> Finance.Depot.exemption_changeset(%{exemption_order_eur: dec("1000")})
      |> Repo.update()

    today = Date.utc_today()

    trades =
      @trades
      |> Enum.with_index()
      |> Enum.map(fn {{isin, name, class, side, qty, price, currency, fx, years, days}, i} ->
        %{
          "isin" => isin,
          "name" => name,
          "asset_class" => class,
          "side" => side,
          "quantity" => dec(qty),
          "price" => dec(price),
          "currency" => currency,
          "fees" => dec("4.90"),
          "fx_rate_eur" => dec(fx),
          "executed_at" => DateTime.new!(trade_date(today, years, days), ~T[10:00:00], "Etc/UTC"),
          "source" => "comdirect",
          "external_id" => "demo-trade-#{i}"
        }
      end)

    {:ok, _} = Trades.upsert_trades(depot, trades)

    for isin <- ["IE00B4L5Y983", "IE00BTJRMP35"],
        do: {:ok, _} = Tax.put_fund_class(scope, isin, "equity")

    # A SAP dividend and quarterly interest on the cash account, all this year.
    dividend = %{
      kind: "dividend",
      isin: "DE0007164600",
      name: "SAP SE",
      received_on: this_year(today, 220),
      gross_eur: dec("58.75"),
      tax_withheld_eur: dec("0"),
      source: "comdirect",
      external_id: "demo-dividend-sap"
    }

    interest =
      for {days, cents} <- [{350, 4_312}, {260, 4_588}, {170, 4_431}, {80, 4_105}],
          do: %{
            kind: "interest",
            name: "Zinsen Verrechnungskonto",
            received_on: this_year(today, days),
            gross_eur: money(cents),
            tax_withheld_eur: dec("0"),
            source: "comdirect",
            external_id: "demo-interest-#{days}"
          }

    # Early in a year several dates clamp to 2 January; keep one of them.
    incomes = [dividend | Enum.uniq_by(interest, & &1.received_on)]
    {:ok, _} = CapitalIncomes.upsert_incomes(depot, incomes)
  end

  # `years` back from today for buys; `days` back for sales, never before
  # 1 January, so the sales always land in the current tax year.
  defp trade_date(today, 0, days), do: this_year(today, days)
  defp trade_date(today, years, _days), do: Date.shift(today, year: years)

  defp this_year(today, days),
    do: Enum.max([Date.add(today, -days), Date.new!(today.year, 1, 2)], Date)

  ## Other collections

  defp create_savings_goals!(scope) do
    [
      %{
        "name" => "Notgroschen",
        "target_amount" => dec("20000"),
        "current_amount" => dec("18500"),
        "description" => "Sechs Monatsausgaben"
      },
      %{
        "name" => "Urlaub 2027",
        "target_amount" => dec("4000"),
        "current_amount" => dec("1250"),
        "target_date" => ~D[2027-07-01],
        "description" => "Portugal mit der Familie"
      },
      %{
        "name" => "Neues Fahrrad",
        "target_amount" => dec("3000"),
        "current_amount" => dec("850"),
        "description" => "Rennrad, gebraucht"
      }
    ]
    |> Enum.each(fn attrs -> {:ok, _} = Savings.create_goal(scope, attrs) end)
  end

  defp create_contracts!(scope) do
    [
      {"Netflix", "Netflix", dec("12.99"), "monthly"},
      {"Fitness FitX", "FitX", dec("34.90"), "monthly"},
      {"Hausrat und Haftpflicht", "HUK-COBURG", dec("78.50"), "monthly"}
    ]
    |> Enum.each(fn {name, counterparty, amount, cadence} ->
      {:ok, contract} =
        Finance.Contracts.create_contract(scope, %{"name" => name, "counterparty" => counterparty})

      ids =
        Repo.all(
          from(t in Transaction,
            where: t.user_id == ^scope.user.id and t.payee == ^counterparty,
            select: t.id
          )
        )

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.insert_all(
        "contract_transactions",
        Enum.map(ids, &%{contract_id: contract.id, transaction_id: &1, inserted_at: now}),
        on_conflict: :nothing
      )

      contract
      |> Ecto.Changeset.change(
        last_analyzed_at: now,
        cadence: cadence,
        occurrences: length(ids),
        latest_amount: amount,
        previous_amount: amount,
        latest_delta_pct: 0.0,
        trend: "stable"
      )
      |> Repo.update!()
    end)
  end

  defp create_rules!(scope, groups) do
    [
      %{
        "name" => "Discounter sind Lebensmittel",
        "group_id" => groups["Lebensmittel"],
        "tags" => ["discount"],
        "expression" => "*ALDI*"
      },
      %{
        "name" => "Tanken",
        "group_id" => groups["Transport"],
        "expression" => "*Shell*"
      },
      %{
        "name" => "Streaming ist Freizeit",
        "group_id" => groups["Freizeit"],
        "expression" => "payee:/^Netflix$/"
      }
    ]
    |> Enum.each(fn attrs -> {:ok, _} = Transactions.create_rule(scope, attrs) end)
  end

  defp set_budgets!(scope) do
    budgets = %{
      "Lebensmittel" => "450",
      "Gastronomie" => "150",
      "Freizeit" => "120",
      "Shopping" => "200",
      "Transport" => "180"
    }

    for {name, limit} <- budgets do
      Repo.get_by!(Finance.TransactionGroup, user_id: scope.user.id, name: name)
      |> Transactions.update_group(%{"monthly_limit" => dec(limit)})
    end
  end

  defp create_filters!(scope, groups) do
    {:ok, _} = SavedFilters.create(scope, "Urlaub", %{"tag" => "urlaub"})

    {:ok, _} =
      SavedFilters.create(scope, "Große Anschaffungen", %{
        "group_id" => Integer.to_string(groups["Shopping"]),
        "all" => "1"
      })
  end

  ## Helpers

  defp tx(account, group_id, date, cents, payee, purpose, extra \\ []) do
    base = %{
      "booking_date" => date,
      "value_date" => date,
      "status" => "BOOK",
      "account_id" => account.id,
      "group_id" => group_id,
      "amount" => money(cents),
      "payee" => payee,
      "purpose" => purpose,
      "transaction_type" => if(cents > 0, do: "Gutschrift", else: "Kartenzahlung"),
      "category_source" => "manual"
    }

    Enum.reduce(extra, base, fn
      {:tags, tags}, acc -> Map.put(acc, "tags", tags)
      {:transaction_type, value}, acc -> Map.put(acc, "transaction_type", value)
      {key, value}, acc -> Map.put(acc, to_string(key), value)
    end)
  end

  defp first_month(months) do
    Date.utc_today()
    |> Date.beginning_of_month()
    |> Date.shift(month: -(months - 1))
  end

  defp on(year, month, day) do
    last = Date.days_in_month(Date.new!(year, month, 1))
    Date.new!(year, month, min(day, last))
  end

  defp rand(range), do: Enum.random(range)

  defp dec(value), do: Decimal.new(value)

  # Integer cents -> Decimal, so amounts never pass through a float.
  defp money(cents) when is_integer(cents) do
    sign = if cents < 0, do: "-", else: ""
    absolute = abs(cents)
    frac = absolute |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    Decimal.new("#{sign}#{div(absolute, 100)}.#{frac}")
  end

  defp summary(user, password, bookings, depot) do
    depot = Repo.preload(depot, :holdings)

    %{
      email: user.email,
      password: password,
      bookings: length(bookings) + 1,
      depot: depot.name,
      holdings: length(depot.holdings),
      categories:
        Repo.aggregate(from(g in Finance.TransactionGroup, where: g.user_id == ^user.id), :count),
      trades: length(@trades)
    }
  end
end
