defmodule Finance.Depots do
  @moduledoc """
  The Depots context — securities accounts and their holdings (positions).

  Holdings track quantity, an optional cost basis, and a cached current price
  fetched by ticker symbol via `Finance.Depots.PriceSource`.

  Prices are stored in the security's own currency; alongside each quote we
  store the rate into EUR (`fx_rate_eur`, see `Finance.Depots.Fx`). Per-row
  display therefore stays native — a US share is shown in USD — while every
  total is summed in EUR so it matches the bank's own figure.

  A position whose rate is missing is *excluded* from totals and reported by
  `fx_status/1`, rather than being counted at 1:1. Counting it would understate
  the portfolio by the FX difference, and silently.

  Cost basis (`purchase_price`) is deliberately left unconverted: it would need
  the rate from the purchase date, which we don't store. Profit is therefore
  shown in the security's own currency — see `Finance.Holding.profit/1`.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Finance.Accounts.Scope
  alias Finance.Banking.LedgerImport
  alias Finance.CapitalIncomes
  alias Finance.Depot
  alias Finance.DepotValueSnapshot
  alias Finance.FirstSeenPosition
  alias Finance.Depots.BrokerageSource
  alias Finance.Depots.Fx
  alias Finance.Depots.PriceSource
  alias Finance.Depots.TradeRepublicSource
  alias Finance.Holding
  alias Finance.Repo
  alias Finance.Trades

  ## Depots

  @doc """
  Lists depots ordered by name, with `:holdings` preloaded and a computed
  `:total` (sum of holding values, EUR-assumed) on each depot.
  """
  def list_depots(%Scope{} = scope) do
    Depot
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> preload(:holdings)
    |> Repo.all()
    |> Enum.map(fn depot ->
      Map.put(depot, :total, sum_values(depot.holdings))
    end)
  end

  def get_depot!(%Scope{} = scope, id), do: Repo.get_by!(Depot, id: id, user_id: scope.user.id)

  def change_depot(%Depot{} = depot, attrs \\ %{}), do: Depot.changeset(depot, attrs)

  def create_depot(%Scope{} = scope, attrs) do
    %Depot{user_id: scope.user.id}
    |> Depot.changeset(attrs)
    |> Repo.insert()
  end

  def update_depot(%Depot{} = depot, attrs) do
    depot
    |> Depot.changeset(attrs)
    |> Repo.update()
  end

  def delete_depot(%Depot{} = depot), do: Repo.delete(depot)

  ## Holdings

  # Holdings have no user_id of their own — ownership is inherited through the
  # depot. This query joins to the depot so every holding access stays scoped.
  defp user_holdings(%Scope{} = scope) do
    from(h in Holding, join: d in assoc(h, :depot), where: d.user_id == ^scope.user.id)
  end

  def get_holding!(%Scope{} = scope, id) do
    user_holdings(scope) |> where([h], h.id == ^id) |> Repo.one!()
  end

  def change_holding(%Holding{} = holding, attrs \\ %{}), do: Holding.changeset(holding, attrs)

  @doc "Creates a holding under `depot`. `depot_id` is set explicitly here."
  def create_holding(%Depot{id: depot_id}, attrs) do
    result =
      %Holding{depot_id: depot_id}
      |> Holding.changeset(attrs)
      |> Repo.insert()

    record_first_seen(result)
    record_snapshot_after(result, depot_id)
    result
  end

  # Keeps the first day a depot held an ISIN; later inserts change nothing.
  defp record_first_seen({:ok, %Holding{isin: isin, depot_id: depot_id}}) when is_binary(isin) do
    now = NaiveDateTime.utc_now(:second)

    Repo.insert_all(
      FirstSeenPosition,
      [
        %{
          depot_id: depot_id,
          isin: isin,
          first_seen_on: Date.utc_today(),
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: [:depot_id, :isin]
    )
  end

  defp record_first_seen(_result), do: :ok

  def update_holding(%Holding{} = holding, attrs) do
    result =
      holding
      |> Holding.changeset(attrs)
      |> Repo.update()

    record_snapshot_after(result, holding.depot_id)
    result
  end

  def delete_holding(%Holding{} = holding) do
    result = Repo.delete(holding)
    record_snapshot_after(result, holding.depot_id)
    result
  end

  defp record_snapshot_after({:ok, _}, depot_id) do
    case Repo.get(Depot, depot_id) do
      nil -> :ok
      depot -> record_snapshot(depot)
    end
  end

  defp record_snapshot_after({:error, _}, _depot_id), do: :ok

  ## Reporting

  @doc """
  Total portfolio value across all holdings, in EUR.
  """
  def portfolio_total(%Scope{} = scope) do
    user_holdings(scope)
    |> Repo.all()
    |> sum_values()
  end

  @doc """
  Asset-class allocation for the pie chart: `[%{label, value}]` (value as float,
  in EUR), grouped by the holding's `type` and sorted by value descending.

  Grouping by `type` is what the UI calls "Anlageklassen". Holdings without an
  EUR value (no price, or no rate) are excluded — slices in different currencies
  aren't comparable — and a class whose holdings are all unpriced is dropped
  instead of showing an empty slice.
  """
  def allocation(%Scope{} = scope) do
    user_holdings(scope)
    |> Repo.all()
    |> Enum.group_by(& &1.type)
    |> Enum.flat_map(fn {type, holdings} ->
      values = holdings |> Enum.map(&Holding.current_value_eur/1) |> Enum.reject(&is_nil/1)

      case values do
        [] -> []
        values -> [%{label: type, value: Decimal.to_float(Enum.reduce(values, &Decimal.add/2))}]
      end
    end)
    |> Enum.sort_by(& &1.value, :desc)
  end

  @doc """
  What the totals are built on: the rates actually applied, and any priced
  position that had to be left out for lack of one.

  Returns `%{rates: %{currency => rate}, unconverted: [currency]}`. The UI shows
  the rates (so a total can be checked against the bank) and warns about
  `unconverted` (so a missing position can't pass for a correct total).
  """
  def fx_status(%Scope{} = scope) do
    holdings =
      user_holdings(scope)
      |> where([h], not is_nil(h.current_price))
      |> Repo.all()

    rates =
      holdings
      |> Enum.reject(&(&1.currency == "EUR"))
      |> Enum.reject(&is_nil(&1.fx_rate_eur))
      |> Map.new(&{&1.currency, &1.fx_rate_eur})

    unconverted =
      holdings
      |> Enum.filter(&Holding.unconverted?/1)
      |> Enum.map(& &1.currency)
      |> Enum.uniq()
      |> Enum.sort()

    %{rates: rates, unconverted: unconverted}
  end

  @doc """
  Fetches fresh quotes for every holding that has a `symbol` and writes the new
  `current_price` / `price_updated_at`, plus the EUR rate for the quote's
  currency. HTTP fetches run concurrently; the DB writes happen in this (the
  caller's) process so the SQL sandbox stays happy in tests.

  FX is resolved *after* the quotes, because a quote can report a different
  currency than the one currently stored — the rate has to follow the fresh
  currency, not the stale one. One request per distinct currency.

  A currency whose rate can't be fetched is reported in `errors` and its
  `fx_rate_eur` is left untouched, so a transient FX outage can't overwrite a
  good rate with a wrong one.

  Returns `%{updated: non_neg_integer, errors: [{holding_name, reason}]}`.
  """
  def refresh_prices(%Scope{} = scope) do
    holdings =
      user_holdings(scope)
      |> where([h], not is_nil(h.symbol) and h.symbol != "")
      |> Repo.all()

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    quotes =
      holdings
      |> Task.async_stream(
        fn holding -> {holding, PriceSource.impl().fetch(holding.symbol)} end,
        timeout: 15_000,
        on_timeout: :kill_task,
        ordered: false
      )
      |> Enum.to_list()

    rates =
      quotes
      |> Enum.flat_map(fn
        {:ok, {_holding, {:ok, quote}}} -> [quote.currency]
        _ -> []
      end)
      |> Fx.rates_to_eur()

    result =
      Enum.reduce(quotes, %{updated: 0, errors: []}, fn
        {:ok, {holding, {:ok, quote}}}, acc ->
          attrs =
            %{current_price: quote.price, currency: quote.currency, price_updated_at: now}
            |> put_fx_rate(quote.currency, rates)

          acc =
            if quote.currency != "EUR" and not Map.has_key?(rates, quote.currency) do
              add_error(acc, holding.name, {:no_fx_rate, quote.currency})
            else
              acc
            end

          case update_holding(holding, attrs) do
            {:ok, _} -> %{acc | updated: acc.updated + 1}
            {:error, _} -> add_error(acc, holding.name, :update_failed)
          end

        {:ok, {holding, {:error, reason}}}, acc ->
          add_error(acc, holding.name, reason)

        {:exit, _reason}, acc ->
          add_error(acc, "?", :timeout)
      end)

    record_all_snapshots(scope)
    result
  end

  @doc """
  Updates `fx_rate_eur` for every priced holding, independently of the quote
  refresh.

  Needed because `refresh_prices/1` only touches holdings that carry a Yahoo
  symbol — provider-synced positions (Comdirect delivers its own prices) have
  none, so without this their rate could only ever be written by a full
  re-sync, which is TAN-gated. Excluding a five-figure position from the total
  until the user can do a TAN dance is the worse trade.

  The cost is that price and rate no longer come from the same instant: the
  price is as of the last sync, the rate as of now. That's still far closer to
  the bank's figure than dropping the position, and it's what the bank itself
  shows — a current rate applied to the latest price.

  One request per distinct currency. Returns
  `%{updated: non_neg_integer, errors: [{currency, reason}]}`.
  """
  def refresh_fx_rates(%Scope{} = scope) do
    currencies =
      user_holdings(scope)
      |> where([h], not is_nil(h.current_price))
      |> select([h], h.currency)
      |> distinct(true)
      |> Repo.all()

    rates = Fx.rates_to_eur(currencies)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    result =
      Enum.reduce(currencies, %{updated: 0, errors: []}, fn currency, acc ->
        case Map.fetch(rates, currency) do
          {:ok, rate} ->
            {count, _} =
              user_holdings(scope)
              |> where([h], h.currency == ^currency)
              |> Repo.update_all(set: [fx_rate_eur: rate, updated_at: now])

            %{acc | updated: acc.updated + count}

          :error ->
            add_error(acc, currency, :no_fx_rate)
        end
      end)

    record_all_snapshots(scope)
    result
  end

  # EUR is always 1. For anything else, only write a rate we actually have —
  # omitting the key leaves the stored value alone.
  defp put_fx_rate(attrs, "EUR", _rates), do: Map.put(attrs, :fx_rate_eur, Decimal.new(1))

  defp put_fx_rate(attrs, currency, rates) do
    case Map.fetch(rates, currency) do
      {:ok, rate} -> Map.put(attrs, :fx_rate_eur, rate)
      :error -> attrs
    end
  end

  defp add_error(acc, name, reason), do: %{acc | errors: [{name, reason} | acc.errors]}

  # Sum of EUR values, skipping holdings that have no price or no usable rate.
  # Always returns a Decimal (zero when nothing is priced). Skipped positions
  # are surfaced via `fx_status/1` so the gap doesn't stay invisible.
  defp sum_values(holdings) do
    Enum.reduce(holdings, Decimal.new(0), fn holding, acc ->
      case Holding.current_value_eur(holding) do
        nil -> acc
        value -> Decimal.add(acc, value)
      end
    end)
  end

  ## Value history

  @doc """
  Writes today's total value for one depot. Called after price/FX refreshes,
  provider syncs and manual holding changes. Idempotent per day.
  """
  def record_snapshot(%Depot{} = depot) do
    depot = Repo.preload(depot, :holdings)
    value = sum_values(depot.holdings)

    %DepotValueSnapshot{depot_id: depot.id}
    |> DepotValueSnapshot.changeset(%{
      date: Date.utc_today(),
      value_eur: value
    })
    |> Repo.insert(
      on_conflict: {:replace, [:value_eur, :updated_at]},
      conflict_target: [:depot_id, :date]
    )
  end

  @doc "Writes today's snapshot for every depot of `scope`."
  def record_all_snapshots(%Scope{} = scope) do
    scope
    |> list_depots()
    |> Enum.each(&record_snapshot/1)

    :ok
  end

  @doc """
  Daily portfolio value series for `from..to`, carrying the last known snapshot
  forward. Returns per-depot rows plus a `Gesamt` row per date.
  """
  def portfolio_history(%Scope{} = scope, %Date{} = from, %Date{} = to) do
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}

    snapshots =
      from(s in DepotValueSnapshot,
        where: s.date <= ^to,
        order_by: [asc: s.date]
      )

    depots =
      Depot
      |> where(user_id: ^scope.user.id)
      |> order_by(asc: :name)
      |> preload(value_snapshots: ^snapshots)
      |> Repo.all()

    {series, totals} = build_history(depots, from, to)
    first_total = List.first(totals) || Decimal.new(0)
    latest_total = List.last(totals) || Decimal.new(0)
    change = Decimal.sub(latest_total, first_total)

    %{
      from: from,
      to: to,
      series: series,
      first_total: first_total,
      latest_total: latest_total,
      change: change,
      change_pct: change_percent(change, first_total)
    }
  end

  defp build_history(depots, from, to) do
    Enum.reduce(Date.range(from, to), {[], []}, fn date, {series, totals} ->
      values =
        Enum.flat_map(depots, fn depot ->
          case snapshot_value(depot, date) do
            nil -> []
            value -> [{depot, value}]
          end
        end)

      if values == [] do
        {series, totals}
      else
        total =
          Enum.reduce(values, Decimal.new(0), fn {_depot, value}, acc ->
            Decimal.add(acc, value)
          end)

        rows =
          Enum.map(values, fn {depot, value} ->
            %{
              "date" => Date.to_iso8601(date),
              "value" => Decimal.to_float(value),
              "depot" => depot.name
            }
          end) ++
            [
              %{
                "date" => Date.to_iso8601(date),
                "value" => Decimal.to_float(total),
                "depot" => "Gesamt"
              }
            ]

        {series ++ rows, totals ++ [total]}
      end
    end)
  end

  defp snapshot_value(%Depot{} = depot, %Date{} = date) do
    snapshots = depot.value_snapshots
    last = snapshots |> Enum.filter(&(Date.compare(&1.date, date) != :gt)) |> List.last()

    cond do
      last ->
        last.value_eur

      snapshots == [] ->
        nil

      Date.compare(date, NaiveDateTime.to_date(depot.inserted_at)) == :lt ->
        nil

      true ->
        List.first(snapshots).value_eur
    end
  end

  defp change_percent(change, opening) do
    if Decimal.equal?(opening, 0) do
      nil
    else
      change
      |> Decimal.div(Decimal.abs(opening))
      |> Decimal.mult(100)
      |> Decimal.round(1)
    end
  end

  @doc "See `Finance.Depots.Performance.compare/4`."
  defdelegate performance(scope, from, to, benchmark),
    to: Finance.Depots.Performance,
    as: :compare

  ## Broker syncs

  @doc """
  Phase 1 of the Comdirect sync: authenticate with Zugangsnummer + PIN and
  request a TAN challenge (mobileTAN → SMS). Returns an opaque session to pass
  to `comdirect_sync/4` together with the TAN the user received.
  """
  def comdirect_login(zugangsnummer, pin) do
    BrokerageSource.impl().login(zugangsnummer, pin)
  end

  @doc """
  Phase 2: activate the session with the entered `tan`, fetch one `part` and
  write it into the local database. Accounts and depots are synced from
  different pages, so a run never touches the other part.

    * `:depots` — each Comdirect depot is matched by `external_id` and has its
      holdings fully replaced. Returns `{:ok, %{depots: d, positions: p}}`.

  The accounts part was removed: accounts and bookings are synced through
  FinTS (`HKSAL`/`HKCAZ`).
  """
  def comdirect_sync(%Scope{} = scope, session, tan, part) when part == :depots do
    result = BrokerageSource.impl().fetch(session, tan, part)

    sync_brokerage(result, scope, %{
      provider: "comdirect_rest",
      source: "comdirect_rest",
      institution_id: "comdirect",
      bank: "comdirect",
      depot_prefix: "Comdirect"
    })
  end

  @doc """
  Stores depots and positions fetched over FinTS (`HKWPD`).

  `depots` is the list returned by `FinTS.Depots.fetch/2`. The depot is
  matched by `external_id` and its holdings are fully replaced.
  """
  def import_fints(%Scope{} = scope, depots, opts \\ []) when is_list(depots) do
    opts = Keyword.merge([depot_prefix: "FinTS", bank: "FinTS"], opts) |> Map.new()

    summary =
      Enum.reduce(depots, %{depots: 0, positions: 0}, fn depot, acc ->
        positions = Enum.map(depot.positions, &fints_position/1)
        {:ok, count} = sync_depot(scope, %{depot | positions: positions}, opts)
        %{depots: acc.depots + 1, positions: acc.positions + count}
      end)

    record_all_snapshots(scope)

    {:ok, summary}
  end

  defp fints_position(position) do
    %{
      name: position.name,
      isin: position.isin,
      wkn: position.wkn,
      type: position.type,
      quantity: decimal(position.quantity),
      nominal: optional_decimal(position.nominal),
      current_price: optional_decimal(position.current_price),
      currency: position.currency || "EUR",
      purchase_price: optional_decimal(position.purchase_price),
      price_updated_at: position.price_updated_at
    }
  end

  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_binary(value), do: Decimal.new(value)
  defp decimal(_value), do: Decimal.new(0)

  defp optional_decimal(nil), do: nil
  defp optional_decimal(value), do: decimal(value)

  @doc """
  Phase 1 of the Trade Republic sync: phone number + PIN start the web login
  and trigger the push notification in the Trade Republic app.

  Returns an opaque session to pass to `trade_republic_sync/4`.
  """
  def trade_republic_login(phone, pin) do
    TradeRepublicSource.impl().login(phone, pin)
  end

  @doc """
  Phase 2: complete the login (push approval, optionally an authenticator
  code), then fetch and store one `part` like `comdirect_sync/4`: `:accounts`
  reads the cash account and its timeline, `:depots` the portfolio.

  While the push is still pending the source returns `{:error,
  {:approval_pending, session}}`; the caller keeps that session and retries.
  """
  def trade_republic_sync(%Scope{} = scope, session, code, part)
      when part in [:accounts, :depots] do
    result = TradeRepublicSource.impl().fetch(session, code, part)

    sync_brokerage(result, scope, %{
      provider: "trade_republic",
      source: "trade_republic_web",
      institution_id: "10012345",
      bank: "Trade Republic",
      depot_prefix: "Trade Republic"
    })
  end

  defp sync_brokerage({:ok, %{depots: depots}}, %Scope{} = scope, opts) do
    summary =
      Enum.reduce(depots, %{depots: 0, positions: 0}, fn depot, acc ->
        {:ok, count} = sync_depot(scope, depot, opts)
        %{depots: acc.depots + 1, positions: acc.positions + count}
      end)

    record_all_snapshots(scope)

    {:ok, summary}
  end

  defp sync_brokerage({:ok, %{ledger: ledger} = result}, %Scope{} = scope, opts) do
    case LedgerImport.import_payload(scope, ledger,
           provider: opts.provider,
           source: opts.source,
           institution_id: opts.institution_id
         ) do
      {:ok, counts} ->
        store_incomes(scope, Map.get(result, :incomes), opts)
        {:ok, Map.take(counts, [:accounts, :inserted, :updated, :adopted, :skipped])}

      {:error, _} = error ->
        error
    end
  end

  defp sync_brokerage({:error, _} = error, %Scope{}, _opts), do: error

  defp sync_depot(
         %Scope{} = scope,
         %{external_id: external_id, display_id: display_id, positions: positions} =
           source_depot,
         opts
       ) do
    # Fetched before the transaction: FX is an HTTP call, and holding a DB
    # transaction open across the network is worth avoiding.
    rates = positions |> Enum.map(& &1.currency) |> Fx.rates_to_eur()

    Repo.transaction(fn ->
      {:ok, depot} =
        upsert_depot_by_external_id(scope, external_id, %{
          name: "#{opts.depot_prefix} #{display_id}",
          bank: opts.bank
        })

      from(h in Holding, where: h.depot_id == ^depot.id) |> Repo.delete_all()

      Enum.each(positions, fn attrs ->
        {:ok, _} = create_holding(depot, put_fx_rate(attrs, attrs.currency, rates))
      end)

      store_trades(depot, Map.get(source_depot, :trades, []))

      length(positions)
    end)
  end

  # Trades feed the tax estimate only; an invalid one is logged rather than
  # failing the positions sync the depot page depends on.
  defp store_trades(_depot, []), do: :ok

  defp store_trades(depot, trades) do
    case Trades.upsert_trades(depot, trades) do
      {:ok, _count} ->
        :ok

      {:error, changeset} ->
        Logger.warning("Depot #{depot.id}: trades not stored: #{inspect(changeset.errors)}")
    end
  end

  # Interest and dividends feed the tax estimate only, like trades: a failure
  # is logged rather than failing the account sync.
  defp store_incomes(_scope, nil, _opts), do: :ok
  defp store_incomes(_scope, %{items: []}, _opts), do: :ok

  defp store_incomes(%Scope{} = scope, %{depot: source_depot, items: items}, opts) do
    {:ok, depot} =
      upsert_depot_by_external_id(scope, source_depot.external_id, %{
        name: "#{opts.depot_prefix} #{source_depot.display_id}",
        bank: opts.bank
      })

    case CapitalIncomes.upsert_incomes(depot, items, dedupe: true) do
      {:ok, _count} ->
        :ok

      {:error, changeset} ->
        Logger.warning("Depot #{depot.id}: incomes not stored: #{inspect(changeset.errors)}")
    end
  end

  defp upsert_depot_by_external_id(%Scope{} = scope, external_id, attrs) do
    case Repo.get_by(Depot, external_id: external_id, user_id: scope.user.id) do
      nil -> %Depot{external_id: external_id, user_id: scope.user.id}
      depot -> depot
    end
    |> Depot.changeset(attrs)
    |> Repo.insert_or_update()
  end
end
