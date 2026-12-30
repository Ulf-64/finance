defmodule Finance.Transactions do
  @moduledoc """
  The Transactions context.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.DismissedSubscription
  alias Finance.Repo
  alias Finance.Rule
  alias Finance.Transaction
  alias Finance.TransactionGroup
  alias Finance.TransactionMatch
  alias Finance.Transactions.AnomalyDetector
  alias Finance.Transactions.BookingAnomalyDetector
  alias Finance.Transactions.MatchDetector
  alias Finance.Transactions.PaypalTransfer
  alias Finance.Transactions.SubscriptionDetector

  # PubSub is per-user: each user's UI subscribes to its own topic so a
  # broadcast never crosses users. Internal mutation paths derive the user_id
  # from the transaction they just changed (`transaction.user_id`).
  def topic(user_id), do: "transactions:#{user_id}"

  def subscribe(%Scope{} = scope) do
    Phoenix.PubSub.subscribe(Finance.PubSub, topic(scope.user.id))
  end

  def broadcast(user_id, message) do
    Phoenix.PubSub.broadcast(Finance.PubSub, topic(user_id), message)
  end

  # SQLite stores :decimal as REAL, so SUM() runs through binary floating point
  # and hands back artefacts (0.1 + 0.2 → 0.30000000000000004) — unacceptable
  # for money. `printf('%.2f', …)` rounds inside SQL and returns a decimal
  # string, which the adapter decodes exactly. `round()` would return a float.
  #
  # A macro rather than a function: Ecto expands query expressions at compile
  # time and rejects ordinary function calls inside `from`.
  defmacro money_sum(expr) do
    quote do
      type(fragment("printf('%.2f', coalesce(sum(?), 0))", unquote(expr)), :decimal)
    end
  end

  @doc """
  Lists transactions sorted by booking_date desc with group preloaded.

  Split parts sort directly behind their parent: `split_key DESC, id ASC`
  keeps the parent first and its parts in creation order. Regular bookings
  have no `split_key` and fall back to their own id.

  Optional filters (all may be combined):
    * `:group_id` — restrict to a single group; `:none` selects bookings
                   without a category
    * `:from_date` — booking_date >= date
    * `:to_date` — booking_date <= date
    * `:search` — case-insensitive LIKE on `payee`, `payer`, `purpose`
                  (matches if any of the three contains the term);
                  blank / `nil` is ignored
    * `:tag` — restricts to transactions whose `tags` array contains the
              given tag (case-sensitive exact match)
    * `:unchecked` — `true` keeps only bookings without a checkmark
    * `:account_group_id` — accounts in that account group or any subgroup
    * `:min_amount` / `:max_amount` — bounds (inclusive) on the absolute
                   amount, so "100" matches both +100 and -100
    * `:status` — `:booked` or `:pending` (see `pending_status?/1`)
    * `:splits` — `:all` (default, parents and parts for the list),
                 `:counted` (only parts, no parent bracket) or `:top`
                 (parents instead of parts, for account statements)
    * `:limit` — caps the number of rows (useful for dashboards)
    * `:before` — `{booking_date, split_key, id}` of the last row already
                 shown; returns only rows that sort after it (keyset
                 pagination)

  `nil` values are ignored.
  """
  def list_transactions(%Scope{} = scope, opts \\ []) do
    scope
    |> filtered_query(opts)
    |> order_by([t],
      desc: t.booking_date,
      desc: fragment("coalesce(?, ?)", t.split_key, t.id),
      asc: t.id
    )
    |> preload([:group, parts: :group])
    |> filter_before(opts[:before])
    |> filter_limit(opts[:limit])
    |> Repo.all()
  end

  @doc """
  Count, income, expenses and net of the transactions matching the filters
  of `list_transactions/2` (`:before` and `:limit` aside), one row per
  currency: `[%{currency:, count:, income:, expenses:, net:}]`, EUR first.
  `expenses` is the absolute sum of negative amounts. Amounts are never
  converted.
  """
  def sum_transactions(%Scope{} = scope, opts \\ []) do
    scope
    |> filtered_query(opts)
    |> group_by([t], fragment("coalesce(?, 'EUR')", t.currency))
    |> select([t], %{
      currency: fragment("coalesce(?, 'EUR')", t.currency),
      count: count(t.id),
      income: money_sum(fragment("CASE WHEN ? > 0 THEN ? ELSE 0 END", t.amount, t.amount)),
      expenses: money_sum(fragment("CASE WHEN ? < 0 THEN -? ELSE 0 END", t.amount, t.amount)),
      net: money_sum(t.amount)
    })
    |> Repo.all()
    |> Enum.sort_by(&{&1.currency != "EUR", &1.currency})
  end

  defp filtered_query(scope, opts) do
    Transaction
    |> where(user_id: ^scope.user.id)
    |> filter_by_splits(opts[:splits])
    |> filter_by_group(opts[:group_id])
    |> filter_by_account(opts[:account_id])
    |> filter_by_from(opts[:from_date])
    |> filter_by_to(opts[:to_date])
    |> filter_by_search(opts[:search])
    |> filter_by_tag(opts[:tag])
    |> filter_unchecked(opts[:unchecked])
    |> filter_by_account_group(scope, opts[:account_group_id])
    |> filter_by_min_amount(opts[:min_amount])
    |> filter_by_max_amount(opts[:max_amount])
    |> filter_by_status(opts[:status])
  end

  # Status values for bookings that are not final yet. Providers and importers
  # use ISO 20022 codes (`PDNG`), the DKB CSV export uses German labels.
  @pending_statuses ["PDNG", "Vorgemerkt"]

  @doc """
  `true` when the booking is only pre-registered (vorgemerkt) by the bank.
  A missing status counts as booked.
  """
  def pending_status?(status), do: status in @pending_statuses

  defp filter_by_splits(query, :counted), do: where(query, [t], t.splitted != 1)
  defp filter_by_splits(query, :top), do: where(query, [t], t.splitted != 2)
  defp filter_by_splits(query, _), do: query

  defp filter_by_group(query, nil), do: query

  defp filter_by_group(query, :none),
    do: where(query, [t], t.splitted != 1 and is_nil(t.group_id))

  defp filter_by_group(query, id), do: where(query, [t], t.group_id == ^id)

  # `:unassigned` selects transactions that have no account yet (post-feature
  # rollout, that's most of the user's history). Numeric id filters to that
  # specific account; nil/empty string skips the filter.
  defp filter_by_account(query, nil), do: query
  defp filter_by_account(query, ""), do: query
  defp filter_by_account(query, :unassigned), do: where(query, [t], is_nil(t.account_id))

  defp filter_by_account(query, id) when is_integer(id),
    do: where(query, [t], t.account_id == ^id)

  defp filter_by_from(query, nil), do: query
  defp filter_by_from(query, %Date{} = d), do: where(query, [t], t.booking_date >= ^d)

  defp filter_by_to(query, nil), do: query
  defp filter_by_to(query, %Date{} = d), do: where(query, [t], t.booking_date <= ^d)

  defp filter_by_search(query, nil), do: query
  defp filter_by_search(query, ""), do: query

  defp filter_by_search(query, term) when is_binary(term) do
    case String.trim(term) do
      "" ->
        query

      trimmed ->
        pattern = "%" <> escape_like(trimmed) <> "%"

        # SQLite's LIKE folds case for ASCII only (`COLLATE NOCASE` has the same
        # limit), so "überweisung" does not find "Überweisung". Everything else
        # behaves like the previous ILIKE. A fully Unicode-aware search needs a
        # normalised column populated in Elixir.
        #
        # The explicit ESCAPE clause matters: PostgreSQL defaults to backslash as
        # the LIKE escape character, SQLite has no default. Without it,
        # `escape_like/1` would turn a search for "100%" into a literal match on
        # `100\%`.
        where(
          query,
          [t],
          fragment("? LIKE ? ESCAPE '\\'", t.payee, ^pattern) or
            fragment("? LIKE ? ESCAPE '\\'", t.payer, ^pattern) or
            fragment("? LIKE ? ESCAPE '\\'", t.purpose, ^pattern) or
            fragment("? LIKE ? ESCAPE '\\'", t.iban, ^pattern)
        )
    end
  end

  # ILIKE treats `%` and `_` as wildcards. User input might include those;
  # escape them so a literal `%` in the search box doesn't accidentally
  # match everything.
  defp escape_like(term) do
    term
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp filter_by_tag(query, nil), do: query
  defp filter_by_tag(query, ""), do: query

  defp filter_by_tag(query, tag) when is_binary(tag) do
    # `tags` is a JSON array stored as TEXT. SQLite has no array containment
    # operator, but json_each turns the array into rows we can compare against.
    where(
      query,
      [t],
      fragment(
        "EXISTS (SELECT 1 FROM json_each(?) WHERE json_each.value = ?)",
        t.tags,
        ^tag
      )
    )
  end

  defp filter_unchecked(query, true), do: where(query, [t], t.checked == false)
  defp filter_unchecked(query, _), do: query

  defp filter_by_account_group(query, _scope, nil), do: query

  defp filter_by_account_group(query, scope, group_id) do
    ids = Finance.AccountGroups.account_ids(scope, group_id)
    where(query, [t], t.account_id in ^ids)
  end

  defp filter_by_min_amount(query, nil), do: query

  defp filter_by_min_amount(query, %Decimal{} = min),
    do: where(query, [t], fragment("abs(?)", t.amount) >= ^Decimal.to_float(min))

  defp filter_by_max_amount(query, nil), do: query

  defp filter_by_max_amount(query, %Decimal{} = max),
    do: where(query, [t], fragment("abs(?)", t.amount) <= ^Decimal.to_float(max))

  defp filter_by_status(query, :pending), do: where(query, [t], t.status in @pending_statuses)

  defp filter_by_status(query, :booked),
    do: where(query, [t], is_nil(t.status) or t.status not in @pending_statuses)

  defp filter_by_status(query, _), do: query

  # Matches the `booking_date DESC, split_key DESC, id ASC` ordering of the
  # list. `split_key` falls back to the row's own id.
  defp filter_before(query, nil), do: query

  defp filter_before(query, {%Date{} = date, key, id}) do
    where(
      query,
      [t],
      t.booking_date < ^date or
        (t.booking_date == ^date and
           (fragment("coalesce(?, ?)", t.split_key, t.id) < ^key or
              (fragment("coalesce(?, ?)", t.split_key, t.id) == ^key and t.id > ^id)))
    )
  end

  defp filter_limit(query, nil), do: query
  defp filter_limit(query, n) when is_integer(n) and n > 0, do: limit(query, ^n)

  @doc """
  Aggregates expenses (negative `amount`) by group within `[from, to]` (inclusive).

  Each pending transaction (`group_id IS NULL`) is bucketed into the virtual
  `"Sonstiges"` row. Returns a list of
  `%{id: group_id | nil, name: binary, total: Decimal.t()}` sorted by `total`
  descending, with `total` being the absolute spend and `id` nil for the
  uncategorized bucket.

  Results are per currency (SPECIFICATION.md §6.11.1): `:currency` defaults to
  EUR, and only bookings and categories of that currency count. Amounts are
  never converted.

  Transfer categories are left out. In a category with `net_refunds` a
  positive booking lowers the total, which can therefore drop below zero.
  """
  def expenses_by_group(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    sum_by_group(scope, from, to, opts, :expenses)
  end

  @doc """
  Aggregates income (positive `amount`) by group within `[from, to]`
  (inclusive), the counterpart of `expenses_by_group/4` with the same row
  shape, options and `"Sonstiges"` bucket.
  """
  def income_by_group(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    sum_by_group(scope, from, to, opts, :income)
  end

  # Expenses are summed with the sign flipped, so a refund netted into its
  # category lowers the category's total.
  defp sum_by_group(scope, from, to, opts, direction) do
    fallback = "Sonstiges"
    currency = Keyword.get(opts, :currency, "EUR")
    sign = if direction == :expenses, do: -1, else: 1

    query =
      from(t in Transaction,
        left_join: g in TransactionGroup,
        as: :flow_category,
        on: g.id == t.group_id,
        where:
          t.user_id == ^scope.user.id and
            t.splitted != 1 and
            t.booking_date >= ^from and t.booking_date <= ^to,
        group_by: [g.id, g.name],
        select: %{
          id: g.id,
          name: coalesce(g.name, ^fallback),
          total: money_sum(fragment("? * ?", t.amount, ^sign))
        },
        order_by: [desc: sum(fragment("? * ?", t.amount, ^sign))]
      )
      |> filter_currency(currency)
      |> where([t, g], is_nil(g.id) or fragment("coalesce(?, 'EUR')", g.currency) == ^currency)
      |> filter_flow(direction)

    query
    |> restrict_accounts(opts[:account_ids])
    |> Repo.all()
  end

  # Joins the booking's category as `:flow_category` unless already joined.
  defp join_flow_category(query) do
    if has_named_binding?(query, :flow_category),
      do: query,
      else:
        join(query, :left, [t], g in TransactionGroup, as: :flow_category, on: g.id == t.group_id)
  end

  # Bookings of a transfer category are neither income nor expenses.
  defp exclude_transfers(query) do
    query
    |> join_flow_category()
    |> where([flow_category: g], is_nil(g.id) or g.transfer == false)
  end

  # What counts as income or expenses: no transfers, and a positive booking
  # in a category with `net_refunds` is a refund on the expenses side.
  defp filter_flow(query, direction) do
    query = exclude_transfers(query)

    case direction do
      :expenses ->
        where(
          query,
          [t, flow_category: g],
          t.amount < 0 or (t.amount > 0 and g.net_refunds == true)
        )

      :income ->
        where(
          query,
          [t, flow_category: g],
          t.amount > 0 and (is_nil(g.id) or g.net_refunds == false)
        )
    end
  end

  @doc """
  Top counterparties (by spend) within `[from, to]`.

  Buckets transactions by `COALESCE(payee, payer)` so income from a counterparty
  and expenses to the same counterparty land together when only one of the two
  fields is populated. Considers only expenses (amount < 0). Rows where both
  payee AND payer are NULL are excluded.

  Options:
    * `:limit` — defaults to 10
    * `:account_ids` — see `restrict_accounts/2`
    * `:currency` — defaults to EUR (see `expenses_by_group/4`)
  """
  def top_counterparties(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    limit = Keyword.get(opts, :limit, 10)
    currency = Keyword.get(opts, :currency, "EUR")

    from(t in Transaction,
      where:
        t.user_id == ^scope.user.id and
          t.splitted != 1 and
          t.booking_date >= ^from and t.booking_date <= ^to and t.amount < 0 and
          (not is_nil(t.payee) or not is_nil(t.payer)),
      group_by: fragment("COALESCE(?, ?)", t.payee, t.payer),
      select: %{
        counterparty: fragment("COALESCE(?, ?)", t.payee, t.payer),
        total: money_sum(fragment("ABS(?)", t.amount)),
        count: count(t.id)
      },
      order_by: [desc: sum(fragment("ABS(?)", t.amount))],
      limit: ^limit
    )
    |> exclude_transfers()
    |> filter_currency(currency)
    |> restrict_accounts(opts[:account_ids])
    |> Repo.all()
  end

  @doc """
  Monthly cashflow for the `months` months ending at `until` (inclusive).

  Each row: `%{month: Date (first of month), income: Decimal, expenses: Decimal,
  net: Decimal}` — sorted ascending so it plots left-to-right. Sums are formed
  in `:currency` (default EUR); amounts are never converted. Transfer
  categories are left out.

  Months with no booking are omitted from the result set; callers that need a
  dense series should zero-fill themselves.
  """
  def cashflow_by_month(%Scope{} = scope, %Date{} = until, months, opts \\ [])
      when is_integer(months) and months > 0 do
    currency = Keyword.get(opts, :currency, "EUR")

    start =
      until
      |> Date.beginning_of_month()
      |> Date.shift(month: -(months - 1))

    # A refund (positive booking in a `net_refunds` category) lowers the
    # month's expenses instead of raising its income.
    rows =
      from(t in Transaction,
        left_join: g in TransactionGroup,
        as: :flow_category,
        on: g.id == t.group_id,
        where:
          t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^start and
            t.booking_date <= ^until,
        group_by: fragment("strftime('%Y-%m-01', ?)", t.booking_date),
        select: %{
          month: type(fragment("strftime('%Y-%m-01', ?)", t.booking_date), :date),
          income:
            money_sum(
              fragment(
                "CASE WHEN ? > 0 AND NOT coalesce(?, 0) THEN ? ELSE 0 END",
                t.amount,
                g.net_refunds,
                t.amount
              )
            ),
          expenses:
            money_sum(
              fragment(
                "CASE WHEN ? < 0 OR coalesce(?, 0) THEN -? ELSE 0 END",
                t.amount,
                g.net_refunds,
                t.amount
              )
            )
        },
        order_by: fragment("strftime('%Y-%m-01', ?)", t.booking_date)
      )
      |> exclude_transfers()
      |> filter_currency(currency)
      |> restrict_accounts(opts[:account_ids])
      |> Repo.all()

    Enum.map(rows, fn row ->
      Map.put(row, :net, Decimal.sub(row.income, row.expenses))
    end)
  end

  @doc """
  Sum of negative-amount transactions in `[from, to]`, returned as a positive
  `Decimal` (i.e. the absolute spend). Returns `Decimal.new(0)` when nothing
  matches. Summed in `:currency` (default EUR); amounts are never converted.
  Transfer categories are left out; refunds in `net_refunds` categories
  lower the sum.
  """
  def expenses_total(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    from(t in Transaction,
      where:
        t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^from and
          t.booking_date <= ^to,
      select: money_sum(fragment("-?", t.amount))
    )
    |> filter_flow(:expenses)
    |> filter_currency(Keyword.get(opts, :currency, "EUR"))
    |> restrict_accounts(opts[:account_ids])
    |> Repo.one()
  end

  @doc """
  Linear forecast of total expenses for the *current* calendar month based on
  what's been spent so far. Returns `%{days_elapsed, days_total, current,
  forecast}` — `forecast` is `nil` early in the month (day 1) when there's
  not enough signal yet.

  Method: `forecast = current_spend × (days_in_month / days_elapsed)`.
  Simple linear projection. Not adjusted for weekday patterns or paychecks —
  that's intentional, anything more clever needs much more data to not lie.
  """
  def expense_forecast_for_current_month(%Scope{} = scope, opts \\ []) do
    today = Date.utc_today()
    month_start = Date.beginning_of_month(today)
    days_elapsed = Date.diff(today, month_start) + 1
    days_total = Date.days_in_month(today)

    current = expenses_total(scope, month_start, today, opts)

    forecast =
      cond do
        # On day 1 the projection would equal current, which is misleading
        # (early-month bookings vary widely) — surface "no forecast yet" instead.
        days_elapsed < 2 -> nil
        Decimal.equal?(current, 0) -> Decimal.new(0)
        true -> project_linear(current, days_elapsed, days_total)
      end

    %{
      days_elapsed: days_elapsed,
      days_total: days_total,
      current: current,
      forecast: forecast
    }
  end

  defp project_linear(%Decimal{} = current, days_elapsed, days_total) do
    current
    |> Decimal.mult(Decimal.new(days_total))
    |> Decimal.div(Decimal.new(days_elapsed))
    |> Decimal.round(2)
  end

  @doc """
  Sum of positive-amount transactions in `[from, to]`. Returns `Decimal.new(0)`
  when nothing matches. Summed in `:currency` (default EUR); amounts are never
  converted. Transfer categories and refunds in `net_refunds` categories do
  not count.
  """
  def income_total(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    from(t in Transaction,
      where:
        t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^from and
          t.booking_date <= ^to,
      select: money_sum(t.amount)
    )
    |> filter_flow(:income)
    |> filter_currency(Keyword.get(opts, :currency, "EUR"))
    |> restrict_accounts(opts[:account_ids])
    |> Repo.one()
  end

  # Report option `:account_ids`: `nil` keeps every booking (including those
  # without an account), a list restricts to bookings of those accounts.
  defp restrict_accounts(query, nil), do: query

  defp restrict_accounts(query, ids) when is_list(ids),
    do: where(query, [t], t.account_id in ^ids)

  # Amounts keep their booking currency; aggregates are formed per currency
  # (SPECIFICATION.md §6.11.1). Rows imported before the currency field
  # existed have no code and count as EUR.
  defp filter_currency(query, "EUR") do
    where(query, [t], is_nil(t.currency) or t.currency == "EUR")
  end

  defp filter_currency(query, currency) when is_binary(currency),
    do: where(query, [t], t.currency == ^currency)

  @doc """
  Detects spending anomalies for the last complete calendar month vs. the
  3 months before it. Delegates to `Finance.Transactions.AnomalyDetector`
  for the actual statistical work — see that module for thresholds.

  Returns a list sorted by severity (high first), then delta_pct desc.
  Empty list means "no anomalies" OR "not enough history" — the UI should
  treat both the same.

  Anomalies are detected per currency (`:currency`, default EUR): a series
  mixing USD and EUR spends would be meaningless.
  """
  def detect_anomalies(%Scope{} = scope, opts \\ []) do
    today = Date.utc_today()
    currency = Keyword.get(opts, :currency, "EUR")

    # Comparison month = last complete calendar month
    comparison_start = today |> Date.beginning_of_month() |> Date.shift(month: -1)

    # Baseline = the 3 months before that
    baseline_start = Date.shift(comparison_start, month: -3)

    # Query bounds: from baseline_start (inclusive) to first of current month (exclusive)
    current_month_start = Date.beginning_of_month(today)

    # Split-aware by construction: parents are brackets, parts are ordinary
    # bookings with their own category.
    rows =
      from(t in Transaction,
        where:
          t.user_id == ^scope.user.id and
            t.splitted != 1 and
            t.amount < 0 and
            t.booking_date >= ^baseline_start and
            t.booking_date < ^current_month_start and
            not is_nil(t.group_id),
        group_by: [t.group_id, fragment("strftime('%Y-%m-01', ?)", t.booking_date)],
        select: %{
          group_id: t.group_id,
          month: type(fragment("strftime('%Y-%m-01', ?)", t.booking_date), :date),
          spend: money_sum(fragment("ABS(?)", t.amount))
        }
      )
      |> exclude_transfers()
      |> filter_currency(currency)
      |> Repo.all()

    histories = build_anomaly_histories(rows, comparison_start, baseline_start)
    AnomalyDetector.detect(histories, comparison_start)
  end

  defp build_anomaly_histories(rows, comparison_start, baseline_start) do
    baseline_months = [
      baseline_start,
      Date.shift(baseline_start, month: 1),
      Date.shift(baseline_start, month: 2)
    ]

    group_ids =
      rows
      |> Enum.map(& &1.group_id)
      |> Enum.uniq()

    groups =
      from(g in TransactionGroup, where: g.id in ^group_ids)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    rows
    |> Enum.group_by(& &1.group_id)
    |> Enum.flat_map(fn {group_id, group_rows} ->
      case Map.get(groups, group_id) do
        nil ->
          []

        group ->
          spends_by_month = Map.new(group_rows, &{&1.month, &1.spend})

          comparison_spend = Map.get(spends_by_month, comparison_start, Decimal.new(0))

          baseline_spends =
            Enum.map(baseline_months, &Map.get(spends_by_month, &1, Decimal.new(0)))

          [
            %{
              group: group,
              baseline_spends: baseline_spends,
              comparison_spend: comparison_spend
            }
          ]
      end
    end)
  end

  @doc """
  Returns one `%{group, budget_amount, budget_interval, period_start,
  period_end, current_spend, progress_pct}` per category with a budget.

  The spend window is the current period of the category's interval (month,
  quarter or year). `apply_to_account_id` narrows the spend to that account;
  the category's `currency` narrows it to bookings in that currency
  (SPECIFICATION.md §6.11.5). `:today` can pin the reference date (tests,
  scheduled checks).

    * `current_spend` is a positive `Decimal` (absolute value of expenses,
      i.e. negative-amount bookings summed and abs'd).
    * `progress_pct` is a float (e.g. `73.5` for 73.5%). Capped at no upper
      bound — values > 100 indicate over-budget.
    * Sorted by `progress_pct` descending so the most-stretched budgets
      surface first.
  """
  def budgets_with_current_spend(%Scope{} = scope, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())

    groups =
      TransactionGroup
      |> where([g], g.user_id == ^scope.user.id and not is_nil(g.budget_amount))
      |> order_by(asc: :name)
      |> Repo.all()

    spends = spend_by_budget(scope, groups, today)

    groups
    |> Enum.map(fn group ->
      {period_start, period_end} = TransactionGroup.budget_period(group.budget_interval, today)
      current_spend = Map.get(spends, group.id, Decimal.new(0))

      progress_pct =
        if Decimal.equal?(group.budget_amount, 0) do
          0.0
        else
          current_spend
          |> Decimal.div(group.budget_amount)
          |> Decimal.mult(100)
          |> Decimal.to_float()
        end

      %{
        group: group,
        budget_amount: group.budget_amount,
        budget_interval: group.budget_interval,
        period_start: period_start,
        period_end: period_end,
        current_spend: current_spend,
        progress_pct: progress_pct
      }
    end)
    |> Enum.sort_by(& &1.progress_pct, :desc)
  end

  # Budgets may cover different windows, accounts and currencies, so the
  # aggregated query runs once per distinct (interval, account, currency)
  # combination. In the common case that is a single query for the month.
  defp spend_by_budget(scope, groups, today) do
    groups
    |> Enum.group_by(&{&1.budget_interval, &1.apply_to_account_id, &1.currency})
    |> Enum.reduce(%{}, fn {{interval, account_id, currency}, _groups}, acc ->
      {from, to} = TransactionGroup.budget_period(interval, today)
      Map.merge(acc, spend_by_group(scope, from, to, account_id, currency))
    end)
  end

  defp spend_by_group(scope, from, to, account_id, currency) do
    # Split-aware: parents are brackets, parts carry category and amount.
    query =
      from(t in Transaction,
        where:
          t.user_id == ^scope.user.id and
            t.splitted != 1 and
            t.booking_date >= ^from and t.booking_date <= ^to and
            t.amount < 0 and
            not is_nil(t.group_id),
        group_by: t.group_id,
        select: {t.group_id, money_sum(fragment("ABS(?)", t.amount))}
      )
      |> filter_currency(currency)

    query
    |> maybe_filter_account(account_id)
    |> Repo.all()
    |> Map.new()
  end

  defp maybe_filter_account(query, nil), do: query

  defp maybe_filter_account(query, account_id),
    do: where(query, [t], t.account_id == ^account_id)

  @doc """
  Returns the list of detected recurring transactions ("subscriptions") for
  the last `:lookback_months` months (default 18). Delegates the pattern
  detection to `Finance.Transactions.SubscriptionDetector` — see that module
  for the criteria.

  Result is sorted by absolute monthly impact descending so the biggest
  recurring lines bubble to the top. Detection runs per currency
  (`:currency`, default EUR): a USD series must not be mistaken for a EUR one.
  """
  def detect_subscriptions(%Scope{} = scope, opts \\ []) do
    lookback_months = Keyword.get(opts, :lookback_months, 18)
    currency = Keyword.get(opts, :currency, "EUR")

    cutoff =
      Date.utc_today()
      |> Date.beginning_of_month()
      |> Date.shift(month: -lookback_months)

    # Compared on the grouping key, not the raw string: a dismissal recorded
    # under one spelling must survive the bank switching to another.
    dismissed =
      scope
      |> dismissed_counterparties()
      |> MapSet.new(&SubscriptionDetector.normalize_counterparty/1)

    # Anchor the detector's `as_of` on the LATEST imported booking, not on
    # wall-clock today. Otherwise a user who hasn't imported recent months
    # sees every monthly subscription as "cancelled" because each one is
    # >45 days past today (45 = 30 × 1.5, the cancellation threshold).
    # Using max(booking_date) means "stale relative to the dataset", which
    # is the honest semantic.
    reference_date = latest_booking_date(scope) || Date.utc_today()

    Transaction
    |> where(
      [t],
      t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^cutoff
    )
    |> select([t], %{
      booking_date: t.booking_date,
      amount: t.amount,
      payee: t.payee,
      payer: t.payer,
      merchant: t.merchant,
      iban: t.iban,
      transaction_type: t.transaction_type
    })
    |> filter_currency(currency)
    |> Repo.all()
    |> SubscriptionDetector.detect(as_of: reference_date, own_ibans: own_ibans(scope))
    |> Enum.reject(fn sub ->
      MapSet.member?(dismissed, SubscriptionDetector.normalize_counterparty(sub.counterparty))
    end)
  end

  defp own_ibans(%Scope{} = scope) do
    Repo.all(
      from a in Account,
        where: a.user_id == ^scope.user.id and not is_nil(a.iban) and a.iban != "",
        select: a.iban
    )
  end

  @doc """
  Latest `booking_date` across all transactions, or `nil` if none exist.
  Used as the temporal anchor for subscription status — see
  `detect_subscriptions/1`. Also surfaced in the `/subscriptions` UI to
  show users when their data is behind wall-clock time.
  """
  def latest_booking_date(%Scope{} = scope) do
    Repo.one(
      from t in Transaction,
        where: t.user_id == ^scope.user.id and t.splitted != 1,
        select: max(t.booking_date)
    )
  end

  @doc """
  Returns the list of currently-dismissed counterparty strings. Cheap lookup
  helper for the detector's post-filter.
  """
  def dismissed_counterparties(%Scope{} = scope) do
    Repo.all(
      from d in DismissedSubscription, where: d.user_id == ^scope.user.id, select: d.counterparty
    )
  end

  @doc """
  Lists `DismissedSubscription` records with their metadata (for the UI
  section that lets users re-enable a dismissed sub).
  """
  def list_dismissed_subscriptions(%Scope{} = scope) do
    Repo.all(
      from d in DismissedSubscription,
        where: d.user_id == ^scope.user.id,
        order_by: [asc: d.counterparty]
    )
  end

  @doc """
  Marks `counterparty` as dismissed. Idempotent — does nothing if already
  dismissed (uniqueness on `counterparty`). `reason` is optional free-text.
  """
  def dismiss_subscription(%Scope{} = scope, counterparty, reason \\ nil)
      when is_binary(counterparty) do
    %DismissedSubscription{user_id: scope.user.id}
    |> DismissedSubscription.changeset(%{counterparty: counterparty, reason: reason})
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:user_id, :counterparty])
  end

  @doc """
  Removes the dismissal — the counterparty will surface again in the next
  detection run. Idempotent.
  """
  def restore_subscription(%Scope{} = scope, counterparty) when is_binary(counterparty) do
    from(d in DismissedSubscription,
      where: d.user_id == ^scope.user.id and d.counterparty == ^counterparty
    )
    |> Repo.delete_all()

    :ok
  end

  @doc """
  Flags single bookings that are far above what the same counterparty usually
  charges. Delegates the statistics to
  `Finance.Transactions.BookingAnomalyDetector`.

  Looks at the last `:lookback_months` (default 18) of expenses, anchored on
  the newest booking rather than wall-clock today, so a stale import is not
  reported as "nothing unusual". Detection runs per currency
  (`:currency`, default EUR).
  """
  def detect_booking_anomalies(%Scope{} = scope, opts \\ []) do
    lookback_months = Keyword.get(opts, :lookback_months, 18)
    currency = Keyword.get(opts, :currency, "EUR")

    reference_date = latest_booking_date(scope) || Date.utc_today()

    cutoff =
      reference_date
      |> Date.beginning_of_month()
      |> Date.shift(month: -lookback_months)

    Transaction
    |> where(
      [t],
      t.user_id == ^scope.user.id and t.splitted != 1 and t.amount < 0 and
        t.booking_date >= ^cutoff
    )
    |> select([t], %{
      id: t.id,
      booking_date: t.booking_date,
      amount: t.amount,
      payee: t.payee,
      payer: t.payer,
      purpose: t.purpose,
      iban: t.iban,
      currency: t.currency
    })
    |> exclude_transfers()
    |> filter_currency(currency)
    |> Repo.all()
    |> BookingAnomalyDetector.detect(as_of: reference_date)
  end

  @doc """
  Proposes duplicate bookings and refunds of earlier expenses. Delegates the
  pairing to `Finance.Transactions.MatchDetector`; only the user's decisions
  are persisted (`transaction_matches`).

  Looks at the last `:lookback_months` (default 18) of bookings, anchored on
  the newest booking, per currency (`:currency`, default EUR).

  Returns `%{duplicates: [...], refunds: [...]}` with pairs the user has not
  already confirmed or dismissed.
  """
  def list_match_candidates(%Scope{} = scope, opts \\ []) do
    lookback_months = Keyword.get(opts, :lookback_months, 18)
    currency = Keyword.get(opts, :currency, "EUR")

    reference_date = latest_booking_date(scope) || Date.utc_today()

    cutoff =
      reference_date
      |> Date.beginning_of_month()
      |> Date.shift(month: -lookback_months)

    Transaction
    |> where(
      [t],
      t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^cutoff
    )
    |> select([t], %{
      id: t.id,
      booking_date: t.booking_date,
      amount: t.amount,
      payee: t.payee,
      payer: t.payer,
      purpose: t.purpose,
      iban: t.iban,
      currency: t.currency,
      splitted: t.splitted,
      split_key: t.split_key
    })
    |> filter_currency(currency)
    |> Repo.all()
    |> MatchDetector.detect(exclude: decided_pairs(scope))
  end

  @doc """
  Confirms a proposed pair. Re-confirming a previously dismissed pair flips it
  to `confirmed` instead of failing on the uniqueness index.
  """
  def confirm_match(%Scope{} = scope, attrs), do: record_match(scope, attrs, "confirmed")

  @doc """
  Dismisses a proposed pair so it is not proposed again. Re-dismissing a
  confirmed pair flips it back.
  """
  def dismiss_match(%Scope{} = scope, attrs), do: record_match(scope, attrs, "dismissed")

  @doc """
  Confirmed pairs, newest decision first, with both bookings preloaded.
  """
  def list_confirmed_matches(%Scope{} = scope) do
    Repo.all(
      from m in TransactionMatch,
        where: m.user_id == ^scope.user.id and m.status == "confirmed",
        order_by: [desc: m.updated_at],
        preload: [:transaction, :matched_transaction]
    )
  end

  @doc """
  Removes a decision, so the pair is proposed again on the next visit.
  """
  def undo_match(%Scope{} = scope, id) when is_integer(id) do
    {count, _} =
      from(m in TransactionMatch, where: m.id == ^id and m.user_id == ^scope.user.id)
      |> Repo.delete_all()

    if count > 0, do: :ok, else: {:error, :not_found}
  end

  defp record_match(scope, attrs, status) do
    with {:ok, transaction_id} <- parse_match_id(match_attr(attrs, :transaction_id)),
         {:ok, matched_id} <- parse_match_id(match_attr(attrs, :matched_transaction_id)),
         {:ok, kind} <- parse_match_kind(match_attr(attrs, :kind)),
         :ok <- ensure_matchable(scope, transaction_id, matched_id) do
      {first, second} =
        if transaction_id < matched_id,
          do: {transaction_id, matched_id},
          else: {matched_id, transaction_id}

      case Repo.get_by(TransactionMatch,
             user_id: scope.user.id,
             transaction_id: first,
             matched_transaction_id: second
           ) do
        nil ->
          %TransactionMatch{user_id: scope.user.id}
          |> TransactionMatch.changeset(%{
            transaction_id: first,
            matched_transaction_id: second,
            kind: kind,
            status: status
          })
          |> Repo.insert()

        existing ->
          existing
          |> TransactionMatch.changeset(%{kind: kind, status: status})
          |> Repo.update()
      end
    end
  end

  defp match_attr(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))

  defp parse_match_id(id) when is_integer(id), do: {:ok, id}

  defp parse_match_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} -> {:ok, value}
      _ -> {:error, :invalid_pair}
    end
  end

  defp parse_match_id(_), do: {:error, :invalid_pair}

  defp parse_match_kind(kind) when kind in ["duplicate", "refund"], do: {:ok, kind}
  defp parse_match_kind(kind) when kind in [:duplicate, :refund], do: {:ok, Atom.to_string(kind)}
  defp parse_match_kind(_), do: {:error, :invalid_kind}

  # Both bookings must belong to the user and be countable rows — a split
  # parent is a bracket around its parts, not a charge that can be duplicated.
  defp ensure_matchable(_scope, id, id), do: {:error, :invalid_pair}

  defp ensure_matchable(scope, first, second) do
    count =
      Repo.aggregate(
        from(t in Transaction,
          where: t.user_id == ^scope.user.id and t.id in ^[first, second] and t.splitted != 1
        ),
        :count
      )

    if count == 2, do: :ok, else: {:error, :not_found}
  end

  defp decided_pairs(scope) do
    Repo.all(
      from m in TransactionMatch,
        where: m.user_id == ^scope.user.id,
        select: {m.transaction_id, m.matched_transaction_id}
    )
    |> MapSet.new()
  end

  def list_pending(opts \\ []) do
    query =
      Transaction
      |> queued_for_classification()
      |> order_by(asc: :id)

    case Keyword.get(opts, :limit) do
      nil -> query
      n when is_integer(n) -> limit(query, ^n)
    end
    |> Repo.all()
  end

  # Scoped count for the UI badge: all of this user's bookings without a
  # category, including the ones deliberately cleared by hand.
  def count_pending(%Scope{} = scope) do
    Transaction
    |> where([t], t.user_id == ^scope.user.id and t.splitted != 1 and is_nil(t.group_id))
    |> Repo.aggregate(:count)
  end

  # Global count for the background classification drain (all users).
  def count_pending do
    Transaction
    |> queued_for_classification()
    |> Repo.aggregate(:count)
  end

  # Bookings without a category that automatic classification may still pick
  # up. A category cleared by hand (`category_source: "manual"`) is a decision
  # and stays empty until the user assigns one.
  defp queued_for_classification(query) do
    where(
      query,
      [t],
      t.splitted != 1 and
        is_nil(t.group_id) and (is_nil(t.category_source) or t.category_source != "manual")
    )
  end

  @doc """
  Returns `%{group_id, count}` for the fallback group ("Sonstiges") if it
  exists AND has at least one transaction. Otherwise `nil`.

  Used by the transaction list to surface a "needs review" banner — the
  Sonstiges bucket holds bookings no rule matched, so surfacing the count
  keeps the fallback from being silently forgotten.
  """
  def review_bucket(%Scope{} = scope, name \\ "Sonstiges") do
    case Repo.get_by(TransactionGroup, name: name, user_id: scope.user.id) do
      nil ->
        nil

      %{id: id} ->
        count =
          from(t in Transaction,
            where: t.user_id == ^scope.user.id and t.splitted != 1 and t.group_id == ^id
          )
          |> Repo.aggregate(:count)

        if count > 0, do: %{group_id: id, count: count}, else: nil
    end
  end

  @doc """
  Sets the group on a transaction and returns the reloaded record with the
  group preloaded. Caller is responsible for broadcasting downstream events.
  """
  def assign_group(%Transaction{} = transaction, %TransactionGroup{} = group, source \\ "auto") do
    transaction
    |> Transaction.changeset(%{group_id: group.id})
    |> Ecto.Changeset.put_change(:category_source, source)
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        # Preload `:parts` so subscribers receiving the broadcast can render
        # split-aware templates without surprises (raw struct from Repo.update
        # leaves the assoc unloaded).
        updated = Repo.preload(updated, parts: :group)
        {:ok, %{updated | group: group}}

      error ->
        error
    end
  end

  @doc """
  Counts how many of the given transactions are involved in a split (parent
  or part). Used by the bulk-action UI to warn that the chosen category will
  overwrite the parts' categories.
  """
  def count_split_transactions(_scope, []), do: 0

  def count_split_transactions(%Scope{} = scope, ids) when is_list(ids) do
    from(t in Transaction,
      where: t.user_id == ^scope.user.id and t.id in ^ids and t.splitted != 0
    )
    |> Repo.aggregate(:count)
  end

  @doc """
  Assigns `group_id` to every transaction whose id is in `ids` in a single
  SQL `UPDATE`. Returns `{count, group}` on success.

  Broadcasts one aggregate `{:transactions_bulk_updated, count}` message so
  subscribers can refresh in bulk instead of receiving one event per row.
  Use `set_group/2` for single-row updates if streaming individual deltas
  matters.
  """
  def bulk_set_group(%Scope{}, [], _group_id), do: {:ok, {0, nil}}

  def bulk_set_group(%Scope{} = scope, ids, group_id) when is_list(ids) do
    case Repo.get_by(TransactionGroup, id: group_id, user_id: scope.user.id) do
      nil ->
        {:error, :group_not_found}

      %TransactionGroup{} = group ->
        # Bulk-set is an "all as X" decision. Selecting a split parent applies
        # the category to its parts too, while keeping the split amounts.
        Repo.transaction(fn ->
          owned = expand_split_ids(scope, ids)

          from(t in Transaction, where: t.id in ^owned)
          |> Repo.update_all(
            set: [group_id: group.id, category_source: "manual", updated_at: now()]
          )
        end)
        |> case do
          {:ok, {count, _}} ->
            if count > 0, do: broadcast(scope.user.id, {:transactions_bulk_updated, count})
            {:ok, {count, group}}

          {:error, _} = err ->
            err
        end
    end
  end

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

  # Selecting a split parent must also reach its parts, otherwise the parent's
  # category would change while the parts keep theirs.
  defp expand_split_ids(%Scope{} = scope, ids) do
    owned =
      from(t in Transaction,
        where: t.user_id == ^scope.user.id and t.id in ^ids,
        select: t.id
      )
      |> Repo.all()

    parents =
      from(t in Transaction,
        where: t.id in ^owned and t.splitted == 1,
        select: t.id
      )
      |> Repo.all()

    children =
      case parents do
        [] ->
          []

        _ ->
          from(t in Transaction,
            where: t.split_key in ^parents and t.splitted == 2,
            select: t.id
          )
          |> Repo.all()
      end

    Enum.uniq(owned ++ children)
  end

  @doc """
  Sets or clears the checkmark ("geprüft") on one of the user's
  transactions and broadcasts `{:transaction_updated, transaction}`.
  """
  def set_checked(%Scope{} = scope, %Transaction{} = transaction, checked)
      when is_boolean(checked) do
    if transaction.user_id == scope.user.id do
      transaction
      |> Ecto.Changeset.change(checked: checked)
      |> Repo.update()
      |> case do
        {:ok, updated} ->
          updated = Repo.preload(updated, [:group, parts: :group], force: true)
          broadcast(scope.user.id, {:transaction_updated, updated})
          {:ok, updated}

        error ->
          error
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  Sets or clears the checkmark on every one of the user's transactions in
  `ids` with a single `UPDATE`. Ids of other users are ignored. Returns
  `{:ok, count}` and broadcasts `{:transactions_bulk_updated, count}`.
  """
  def bulk_set_checked(%Scope{} = scope, ids, checked)
      when is_list(ids) and is_boolean(checked) do
    {count, _} =
      from(t in Transaction, where: t.user_id == ^scope.user.id and t.id in ^ids)
      |> Repo.update_all(set: [checked: checked, updated_at: now()])

    if count > 0, do: broadcast(scope.user.id, {:transactions_bulk_updated, count})
    {:ok, count}
  end

  @doc "Number of the user's bookings without a checkmark."
  def count_unchecked(%Scope{} = scope) do
    Transaction
    |> where([t], t.user_id == ^scope.user.id and t.splitted != 1 and t.checked == false)
    |> Repo.aggregate(:count)
  end

  @doc """
  Manually assigns the group identified by `group_id` to a transaction.
  Broadcasts on success.
  """
  def set_group(%Scope{} = scope, %Transaction{} = transaction, group_id) do
    with %TransactionGroup{} = group <-
           Repo.get_by(TransactionGroup, id: group_id, user_id: scope.user.id),
         {:ok, updated} <- assign_group(transaction, group, "manual") do
      broadcast(scope.user.id, {:transaction_updated, updated})
      {:ok, updated}
    else
      nil -> {:error, :group_not_found}
      other -> other
    end
  end

  # Bucket for bookings that no rule matched.
  @fallback_label "Sonstiges"

  @doc """
  Classifies a single transaction and persists the resulting group.

  Pipeline:
  1. A PayPal direct debit and its funding row on the PayPal account
     (`PaypalTransfer`) both move to the transfer category, before any rule.
     A manually categorized counterpart keeps its category.
  2. The first active rule (by `position`) whose expression matches wins.
  3. A booking whose counterparty IBAN belongs to one of the user's own
     accounts moves to the transfer category (`"Umbuchung"`), so it counts
     as neither income nor expense.
  4. Otherwise the booking lands in the `"Sonstiges"` fallback bucket so it
     leaves the pending queue — otherwise it would block the ClassifyPending
     action from ever making progress on the rows behind it. The user can
     re-categorize via the review banner.

  Returns `:ok` if a group was assigned (and broadcast happened), `:skip`
  only on genuine persistence errors.
  """
  def reclassify(%Transaction{} = transaction) do
    case PaypalTransfer.counterpart(transaction) do
      %Transaction{} = counterpart ->
        if counterpart.category_source != "manual",
          do: assign_label(counterpart, PaypalTransfer.category())

        assign_label(transaction, PaypalTransfer.category())

      nil ->
        case first_matching_rule(transaction) do
          %Rule{} = rule ->
            apply_rule(transaction, rule)

          nil ->
            assign_fallback(transaction)
        end
    end
  end

  defp assign_fallback(transaction) do
    if own_account_counterparty?(transaction),
      do: assign_transfer(transaction),
      else: assign_label(transaction, @fallback_label)
  end

  defp own_account_counterparty?(%Transaction{iban: iban, user_id: user_id})
       when is_binary(iban) and iban != "" do
    iban = normalize_iban(iban)

    Repo.all(
      from a in Account,
        where: a.user_id == ^user_id and not is_nil(a.iban) and a.iban != "",
        select: a.iban
    )
    |> Enum.any?(&(normalize_iban(&1) == iban))
  end

  defp own_account_counterparty?(_transaction), do: false

  defp normalize_iban(iban), do: iban |> String.replace(~r/\s/, "") |> String.upcase()

  # Like `assign_label/2` with the transfer category. A newly created
  # category is marked as a transfer; an existing one keeps the user's
  # settings.
  defp assign_transfer(transaction) do
    name = PaypalTransfer.category()

    {:ok, group} =
      case Repo.get_by(TransactionGroup, name: name, user_id: transaction.user_id) do
        %TransactionGroup{} = group ->
          {:ok, group}

        nil ->
          %TransactionGroup{user_id: transaction.user_id}
          |> TransactionGroup.changeset(%{name: name, transfer: true})
          |> Repo.insert(
            on_conflict: {:replace, [:name]},
            conflict_target: [:user_id, :name],
            returning: true
          )
      end

    case assign_group(transaction, group) do
      {:ok, updated} ->
        broadcast(updated.user_id, {:transaction_updated, updated})
        :ok

      _ ->
        :skip
    end
  end

  # Returns the first active rule (ordered by position) whose expression
  # matches `transaction`, or `nil`. Deliberately loaded fresh per call — the
  # rules table is tiny and the agent processes one transaction at a time.
  defp first_matching_rule(transaction) do
    transaction = Repo.preload(transaction, :account)

    active_rules(transaction.user_id)
    |> Enum.find(&Rule.matches?(&1, transaction))
  end

  # Active rules in first-match-wins order, each parsed once.
  defp active_rules(user_id) do
    Rule
    |> where([r], r.user_id == ^user_id and r.active == true)
    |> order_by(asc: :position, asc: :id)
    |> preload(:group)
    |> Repo.all()
    |> Enum.map(&Rule.compile/1)
  end

  # Applies a matched rule: assigns the rule's group AND merges its tags into
  # the transaction's existing tags, in a single update. Returns `:ok | :skip`
  # to fit the `ClassifyPending` agent loop (same contract as `assign_label/2`).
  defp apply_rule(%Transaction{} = transaction, %Rule{} = rule) do
    merged_tags = Enum.uniq((transaction.tags || []) ++ rule.tags)

    transaction
    |> Transaction.changeset(%{group_id: rule.group_id, tags: merged_tags})
    |> Ecto.Changeset.put_change(:category_source, "rule")
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        updated = Repo.preload(updated, [:group, parts: :group])
        broadcast(updated.user_id, {:transaction_updated, updated})
        :ok

      _ ->
        :skip
    end
  end

  defp assign_label(transaction, label) do
    with {:ok, group} <- find_or_create_group(transaction.user_id, label),
         {:ok, updated} <- assign_group(transaction, group) do
      broadcast(updated.user_id, {:transaction_updated, updated})
      :ok
    else
      _ -> :skip
    end
  end

  @doc """
  Fire-and-forget: ask the classification agent to process the next pending
  transaction. The action itself re-triggers as long as more remain.

  No-op when `:auto_classify_on_import` is disabled (set in test config) so
  background work never collides with the SQL sandbox in tests.
  """
  def classify_pending_async do
    alias Finance.Transactions.ClassificationAgent

    cond do
      not Application.get_env(:finance, :auto_classify_on_import, true) ->
        :ok

      true ->
        signal = Jido.Signal.new!(%{type: "classify_pending", source: "/finance/transactions"})

        case Finance.Jido.whereis(ClassificationAgent.id()) do
          pid when is_pid(pid) -> Jido.AgentServer.cast(pid, signal)
          _ -> :ok
        end
    end
  end

  def get_transaction!(%Scope{} = scope, id) do
    Transaction
    |> where(user_id: ^scope.user.id)
    |> preload([:group, parts: :group])
    |> Repo.get!(id)
  end

  # Reload by id without a scope — only for internal callers that already hold
  # an owned transaction (split mutations) and just need the fresh, preloaded
  # struct to broadcast.
  defp reload_transaction!(id) do
    Transaction
    |> preload([:group, parts: :group])
    |> Repo.get!(id)
  end

  @doc """
  Returns the parts of a split parent, oldest first (with `:group` preloaded).
  """
  def list_parts(%Transaction{id: id}) do
    from(t in Transaction,
      where: t.split_key == ^id and t.splitted == 2,
      order_by: [asc: :id],
      preload: :group
    )
    |> Repo.all()
  end

  @doc """
  Splits `amount` off `transaction` (SPECIFICATION.md §8.5).

  The first split turns the booking into a split parent and creates a
  remainder copy; later splits reduce the remainder in place. `attrs` carries
  the part's `"amount"` (absolute value; the booking's sign is applied), plus
  optional `"payee"`, `"purpose"` and `"group_id"`. Fields the caller leaves
  out are inherited from the transaction.

  Returns `{:ok, remainder}` — the new basis for the next split — or
  `{:ok, nil}` when the remainder became zero. Errors:

    * `:pending_transaction` — only booked bookings can be split
    * `:split_parent` — a parent is only a bracket, split a part instead
    * `:invalid_amount` / `:zero_amount` / `:amount_exceeds_remainder`
  """
  def split_transaction(%Transaction{} = transaction, attrs, opts \\ []) do
    with :ok <- ensure_split_booked(transaction),
         :ok <- ensure_not_parent(transaction),
         {:ok, amount} <- parse_split_amount(fetch_attr(attrs, "amount")),
         {:ok, amount} <- signed_split_amount(amount, transaction.amount),
         :ok <- ensure_amount_fits(amount, transaction.amount),
         {:ok, group_id} <- normalize_group_id(fetch_attr(attrs, "group_id"), transaction.user_id) do
      result =
        Repo.transaction(fn ->
          do_split(transaction, amount, attrs, group_id, opts)
        end)

      case result do
        {:ok, remainder} ->
          broadcast(transaction.user_id, {:transactions_bulk_updated, 1})
          {:ok, remainder}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Splits the value-added tax off `transaction` (§8.5.3 "USt-Split").

  The tax portion becomes a part with `"(<rate>% USt)"` in the name and
  `"(brutto)"` in the purpose; the remainder is marked `"(Netto)"`. Rates
  follow the German defaults (19 % and 7 %).
  """
  def split_vat(%Transaction{} = transaction, rate) do
    if rate in 1..99 do
      with :ok <- ensure_split_booked(transaction),
           :ok <- ensure_not_parent(transaction),
           tax = tax_portion(transaction.amount, rate),
           false <- Decimal.equal?(tax, Decimal.new(0)) do
        name = append_label(transaction.payee || transaction.payer, "(#{rate}% USt)")

        attrs = %{
          "amount" => Decimal.abs(tax),
          "payee" => name,
          "purpose" => append_label(transaction.purpose, "(brutto)"),
          "group_id" => transaction.group_id
        }

        split_transaction(transaction, attrs, append_to_name: "(Netto)")
      else
        true -> {:error, :nothing_to_split}
        error -> error
      end
    else
      {:error, :invalid_rate}
    end
  end

  @doc """
  Undoes a split: removes every part and turns the parent back into a normal
  booking, keeping the original amount. Returns `{:ok, transaction}`.
  """
  def merge_split(%Transaction{splitted: 1} = transaction) do
    result =
      Repo.transaction(fn ->
        from(t in Transaction, where: t.split_key == ^transaction.id and t.splitted == 2)
        |> Repo.delete_all()

        transaction
        |> Ecto.Changeset.change(splitted: 0, split_key: transaction.id)
        |> Repo.update!()
      end)

    case result do
      {:ok, parent} ->
        broadcast(transaction.user_id, {:transactions_bulk_updated, 1})
        {:ok, reload_transaction!(parent.id)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def merge_split(%Transaction{}), do: {:error, :not_a_split_parent}

  ## Split internals

  defp ensure_split_booked(%Transaction{status: status}) do
    if pending_status?(status), do: {:error, :pending_transaction}, else: :ok
  end

  defp ensure_not_parent(%Transaction{splitted: 1}), do: {:error, :split_parent}
  defp ensure_not_parent(_), do: :ok

  defp parse_split_amount(nil), do: {:error, :invalid_amount}
  defp parse_split_amount(""), do: {:error, :invalid_amount}

  defp parse_split_amount(value) do
    value = value |> to_string() |> String.trim() |> String.replace(",", ".")

    case Decimal.parse(value) do
      {amount, ""} -> {:ok, Decimal.abs(amount)}
      _ -> {:error, :invalid_amount}
    end
  end

  defp signed_split_amount(amount, transaction_amount) do
    cond do
      Decimal.equal?(amount, Decimal.new(0)) ->
        {:error, :zero_amount}

      Decimal.negative?(transaction_amount) ->
        {:ok, Decimal.negate(amount)}

      true ->
        {:ok, amount}
    end
  end

  defp ensure_amount_fits(amount, transaction_amount) do
    if Decimal.compare(Decimal.abs(amount), Decimal.abs(transaction_amount)) == :gt,
      do: {:error, :amount_exceeds_remainder},
      else: :ok
  end

  defp do_split(transaction, part_amount, attrs, group_id, opts) do
    {parent, remainder} =
      case transaction.splitted do
        2 ->
          {Repo.get!(Transaction, transaction.split_key), transaction}

        _ ->
          parent =
            transaction
            |> Ecto.Changeset.change(splitted: 1, split_key: transaction.id)
            |> Repo.update!()

          {parent, copy_as_part!(transaction, parent.id)}
      end

    insert_part!(transaction, parent.id, part_amount, attrs, group_id)
    remainder = update_remainder!(remainder, part_amount, opts)

    if remainder, do: reload_transaction!(remainder.id), else: nil
  end

  # The remainder starts as a copy of the original booking so subsequent
  # splits keep working on a real row with its own id.
  defp copy_as_part!(transaction, parent_id) do
    %Transaction{}
    |> Ecto.Changeset.change(%{
      user_id: transaction.user_id,
      account_id: transaction.account_id,
      booking_date: transaction.booking_date,
      value_date: transaction.value_date,
      status: transaction.status,
      payer: transaction.payer,
      payee: transaction.payee,
      purpose: transaction.purpose,
      transaction_type: transaction.transaction_type,
      iban: transaction.iban,
      amount: transaction.amount,
      creditor_id: transaction.creditor_id,
      mandate_reference: transaction.mandate_reference,
      customer_reference: transaction.customer_reference,
      checked: transaction.checked,
      currency: transaction.currency,
      end_to_end_reference: transaction.end_to_end_reference,
      purpose_code: transaction.purpose_code,
      group_id: transaction.group_id,
      category_source: transaction.category_source,
      splitted: 2,
      split_key: parent_id
    })
    |> Repo.insert!()
  end

  defp insert_part!(transaction, parent_id, amount, attrs, group_id) do
    %Transaction{}
    |> Ecto.Changeset.change(%{
      user_id: transaction.user_id,
      account_id: transaction.account_id,
      booking_date: transaction.booking_date,
      value_date: transaction.value_date,
      status: transaction.status,
      payer: transaction.payer,
      payee: fetch_attr(attrs, "payee") || transaction.payee,
      purpose: fetch_attr(attrs, "purpose") || transaction.purpose,
      transaction_type: transaction.transaction_type,
      iban: transaction.iban,
      amount: amount,
      creditor_id: transaction.creditor_id,
      mandate_reference: transaction.mandate_reference,
      customer_reference: transaction.customer_reference,
      checked: false,
      currency: transaction.currency,
      end_to_end_reference: transaction.end_to_end_reference,
      purpose_code: transaction.purpose_code,
      group_id: group_id || transaction.group_id,
      category_source: if(group_id, do: "manual", else: transaction.category_source),
      splitted: 2,
      split_key: parent_id
    })
    |> Repo.insert!()
  end

  defp update_remainder!(remainder, part_amount, opts) do
    remaining = Decimal.sub(remainder.amount, part_amount)

    if Decimal.equal?(remaining, 0) do
      Repo.delete!(remainder)
      nil
    else
      remainder
      |> Ecto.Changeset.change(%{
        amount: remaining,
        payee: append_label(remainder.payee, opts[:append_to_name]),
        purpose: append_label(remainder.purpose, opts[:append_to_purpose])
      })
      |> Repo.update!()
    end
  end

  defp append_label(nil, _suffix), do: nil
  defp append_label(label, nil), do: label
  defp append_label(label, ""), do: label

  defp append_label(label, suffix) when is_binary(label),
    do: "#{label} #{suffix}" |> String.trim()

  defp tax_portion(amount, rate) do
    gross = Decimal.abs(amount)
    net = gross |> Decimal.mult(100) |> Decimal.div(Decimal.new(100 + rate)) |> Decimal.round(2)

    gross
    |> Decimal.sub(net)
    |> then(&if(Decimal.negative?(amount), do: Decimal.negate(&1), else: &1))
  end

  defp fetch_attr(attrs, key) when is_map(attrs),
    do: Map.get(attrs, key) || Map.get(attrs, key_name(key))

  defp key_name("amount"), do: :amount
  defp key_name("payee"), do: :payee
  defp key_name("purpose"), do: :purpose
  defp key_name("group_id"), do: :group_id

  defp normalize_group_id(nil, _user_id), do: {:ok, nil}
  defp normalize_group_id("", _user_id), do: {:ok, nil}

  defp normalize_group_id(id, user_id) when is_integer(id),
    do: check_owned_group(id, user_id)

  defp normalize_group_id(id, user_id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> check_owned_group(id, user_id)
      _ -> {:error, :group_not_found}
    end
  end

  defp check_owned_group(id, user_id) do
    if Repo.exists?(from g in TransactionGroup, where: g.id == ^id and g.user_id == ^user_id) do
      {:ok, id}
    else
      {:error, :group_not_found}
    end
  end

  def create_transaction(%Scope{} = scope, attrs \\ %{}) do
    %Transaction{user_id: scope.user.id}
    |> Transaction.changeset(attrs)
    |> put_manual_category_source()
    |> put_account_currency()
    |> validate_own_references(scope.user.id)
    |> Repo.insert()
  end

  def update_transaction(%Transaction{} = transaction, attrs) do
    transaction
    |> Transaction.changeset(attrs)
    |> put_manual_category_source()
    |> put_account_currency()
    |> validate_own_references(transaction.user_id)
    |> Repo.update()
  end

  # A manually created booking inherits the currency of its account
  # (SPECIFICATION.md §6.11.1). Provider rows bring their own currency.
  defp put_account_currency(changeset) do
    if Ecto.Changeset.get_field(changeset, :currency) do
      changeset
    else
      case Ecto.Changeset.get_field(changeset, :account_id) do
        nil ->
          changeset

        id ->
          case Repo.get(Account, id) do
            nil -> changeset
            account -> Ecto.Changeset.put_change(changeset, :currency, account.currency || "EUR")
          end
      end
    end
  end

  # The form lists only the user's own accounts and categories; validating the
  # ids here keeps forged params from linking a booking to someone else's data.
  defp validate_own_references(changeset, user_id) do
    changeset
    |> Ecto.Changeset.validate_change(:account_id, fn _, id ->
      if is_nil(id) or
           Repo.exists?(from a in Account, where: a.id == ^id and a.user_id == ^user_id),
         do: [],
         else: [account_id: "ist kein eigenes Konto"]
    end)
    |> Ecto.Changeset.validate_change(:group_id, fn _, id ->
      if is_nil(id) or
           Repo.exists?(
             from g in TransactionGroup,
               where: g.id == ^id and g.user_id == ^user_id
           ),
         do: [],
         else: [group_id: "ist keine eigene Kategorie"]
    end)
  end

  # A category picked — or cleared — in the transaction form is a manual
  # decision: rules and the background classification must leave it alone.
  # Only an actual change counts — saving other fields leaves a rule-assigned
  # category's source untouched.
  defp put_manual_category_source(changeset) do
    case Ecto.Changeset.fetch_change(changeset, :group_id) do
      {:ok, _} -> Ecto.Changeset.put_change(changeset, :category_source, "manual")
      :error -> changeset
    end
  end

  def delete_transaction(%Transaction{} = transaction) do
    Repo.delete(transaction)
  end

  def change_transaction(%Transaction{} = transaction, attrs \\ %{}) do
    Transaction.changeset(transaction, attrs)
  end

  def list_groups(%Scope{} = scope) do
    TransactionGroup
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> Repo.all()
  end

  @doc "The currency of a category, or nil when it doesn't exist."
  @spec group_currency(%Scope{}, integer()) :: String.t() | nil
  def group_currency(%Scope{} = scope, id) when is_integer(id) do
    TransactionGroup
    |> where([g], g.user_id == ^scope.user.id and g.id == ^id)
    |> select([g], g.currency)
    |> Repo.one()
  end

  @doc """
  The currencies the user actually holds — from accounts and bookings, with
  pre-currency rows counting as EUR. Sorted EUR first, then alphabetically.
  Used by the report/account filters to keep currencies apart instead of
  adding them up.
  """
  @spec list_currencies(%Scope{}) :: [String.t()]
  def list_currencies(%Scope{} = scope) do
    booking_currencies =
      from(t in Transaction,
        where: t.user_id == ^scope.user.id,
        select: fragment("coalesce(?, 'EUR')", t.currency),
        distinct: true
      )
      |> Repo.all()

    account_currencies =
      from(a in Account,
        where: a.user_id == ^scope.user.id,
        select: fragment("coalesce(?, 'EUR')", a.currency),
        distinct: true
      )
      |> Repo.all()

    (booking_currencies ++ account_currencies)
    |> Enum.concat(["EUR"])
    |> Enum.uniq()
    |> Enum.sort_by(&{&1 != "EUR", &1})
  end

  @doc """
  Returns the list of groups with an extra `:split_count` virtual key — how
  many split parts reference each group. Used by the category admin to warn
  before deleting a group that is used by split parts (they would lose their
  category).

  One aggregation query, then in-memory join — no N+1.
  """
  def list_groups_with_split_counts(%Scope{} = scope) do
    counts =
      from(t in Transaction,
        where: t.user_id == ^scope.user.id and t.splitted == 2 and not is_nil(t.group_id),
        group_by: t.group_id,
        select: {t.group_id, count(t.id)}
      )
      |> Repo.all()
      |> Map.new()

    list_groups(scope)
    |> Enum.map(fn group ->
      Map.put(group, :split_count, Map.get(counts, group.id, 0))
    end)
  end

  @doc """
  Returns the group with the given name, creating it if it does not exist yet.
  Race-safe via the unique index on `name`.
  """
  def find_or_create_group(user_id, name) when is_integer(user_id) and is_binary(name) do
    case Repo.get_by(TransactionGroup, name: name, user_id: user_id) do
      %TransactionGroup{} = group ->
        {:ok, group}

      nil ->
        %TransactionGroup{user_id: user_id}
        |> TransactionGroup.changeset(%{name: name})
        |> Repo.insert(
          on_conflict: {:replace, [:name]},
          conflict_target: [:user_id, :name],
          returning: true
        )
    end
  end

  def get_group!(%Scope{} = scope, id),
    do: Repo.get_by!(TransactionGroup, id: id, user_id: scope.user.id)

  @doc """
  Creates a `TransactionGroup`.
  """
  def create_group(%Scope{} = scope, attrs) do
    %TransactionGroup{user_id: scope.user.id}
    |> TransactionGroup.changeset(attrs)
    |> validate_own_category_group(scope.user.id)
    |> validate_own_apply_to_account(scope.user.id)
    |> Repo.insert()
  end

  @doc """
  Updates a `TransactionGroup`.
  """
  def update_group(%TransactionGroup{} = group, attrs) do
    group
    |> TransactionGroup.changeset(attrs)
    |> validate_own_category_group(group.user_id)
    |> validate_own_apply_to_account(group.user_id)
    |> Repo.update()
  end

  # A category may only be placed into one of its owner's category groups.
  defp validate_own_category_group(changeset, user_id) do
    Ecto.Changeset.validate_change(changeset, :category_group_id, fn _, group_id ->
      if Repo.exists?(
           from(g in Finance.CategoryGroup, where: g.id == ^group_id and g.user_id == ^user_id)
         ),
         do: [],
         else: [category_group_id: "ist keine eigene Gruppe"]
    end)
  end

  # A budget may only be narrowed to one of the owner's accounts.
  defp validate_own_apply_to_account(changeset, user_id) do
    Ecto.Changeset.validate_change(changeset, :apply_to_account_id, fn _, account_id ->
      if is_nil(account_id) or
           Repo.exists?(from(a in Account, where: a.id == ^account_id and a.user_id == ^user_id)),
         do: [],
         else: [apply_to_account_id: "ist kein eigenes Konto"]
    end)
  end

  @doc """
  Deletes a `TransactionGroup`. Assigned transactions get `group_id` nilified
  via the FK cascade and are queued for classification again: their category
  source is reset first, so a former manual assignment doesn't read as a
  deliberately cleared category.
  """
  def delete_group(%TransactionGroup{} = group) do
    Repo.transaction(fn ->
      from(t in Transaction, where: t.group_id == ^group.id)
      |> Repo.update_all(set: [category_source: nil])

      case Repo.delete(group) do
        {:ok, deleted} -> deleted
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
    |> tap(fn
      {:ok, _} -> classify_pending_async()
      _ -> :ok
    end)
  end

  @doc """
  Deletes one of the user's categories only when nothing uses it: no
  transaction (including split parts) and no rule points to it.
  """
  @spec delete_unused_group(%Scope{}, integer()) ::
          {:ok, %TransactionGroup{}}
          | {:error, :not_found | {:in_use, non_neg_integer(), non_neg_integer()}}
  def delete_unused_group(%Scope{} = scope, id) do
    case Repo.get_by(TransactionGroup, id: id, user_id: scope.user.id) do
      nil ->
        {:error, :not_found}

      group ->
        transactions =
          Repo.aggregate(from(t in Transaction, where: t.group_id == ^group.id), :count)

        rules = Repo.aggregate(from(r in Rule, where: r.group_id == ^group.id), :count)

        if transactions == 0 and rules == 0,
          do: delete_group(group),
          else: {:error, {:in_use, transactions, rules}}
    end
  end

  @doc """
  Updates one of the user's categories by id, e.g. to rename it or move it
  into another category group (`category_group_id`, `nil` for none).
  """
  @spec update_own_group(%Scope{}, integer(), map()) ::
          {:ok, %TransactionGroup{}} | {:error, :not_found | Ecto.Changeset.t()}
  def update_own_group(%Scope{} = scope, id, attrs) do
    case Repo.get_by(TransactionGroup, id: id, user_id: scope.user.id) do
      nil -> {:error, :not_found}
      group -> update_group(group, attrs)
    end
  end

  @doc """
  Merges one of the user's categories into another: its transactions
  (including split parts) and rules move to the target, then the source is
  deleted. Both categories must share a currency.
  """
  @spec merge_group(%Scope{}, integer(), integer()) ::
          {:ok,
           %{
             target: %TransactionGroup{},
             transactions: non_neg_integer(),
             rules: non_neg_integer()
           }}
          | {:error, :not_found | :same_category | :currency_mismatch}
  def merge_group(%Scope{} = scope, source_id, target_id) do
    source = Repo.get_by(TransactionGroup, id: source_id, user_id: scope.user.id)
    target = Repo.get_by(TransactionGroup, id: target_id, user_id: scope.user.id)

    cond do
      is_nil(source) or is_nil(target) ->
        {:error, :not_found}

      source.id == target.id ->
        {:error, :same_category}

      source.currency != target.currency ->
        {:error, :currency_mismatch}

      true ->
        Repo.transaction(fn ->
          {transactions, _} =
            from(t in Transaction, where: t.group_id == ^source.id)
            |> Repo.update_all(set: [group_id: target.id])

          {rules, _} =
            from(r in Rule, where: r.group_id == ^source.id)
            |> Repo.update_all(set: [group_id: target.id])

          Repo.delete!(source)
          %{target: target, transactions: transactions, rules: rules}
        end)
    end
  end

  def change_group(%TransactionGroup{} = group, attrs \\ %{}),
    do: TransactionGroup.changeset(group, attrs)

  # Initial category set for a new user. `Sonstiges` is deliberately not
  # seeded — it is the fallback bucket and gets created on first use.
  @default_groups [
    "Lebensmittel",
    "Wohnen und Miete",
    "Versorger",
    "Versicherung",
    "Transport",
    "Gesundheit",
    "Freizeit",
    "Shopping",
    "Gastronomie",
    "Einkommen",
    "Bankgebühren",
    "Auto"
  ]

  @doc """
  Seeds a new user's categories with the default set, unless the user already
  has at least one category. Called once per user at registration (see
  `Finance.Accounts`). Existing groups are not touched — the user is in
  control once any category is set up.
  """
  def seed_default_groups(%Scope{} = scope) do
    has_groups? =
      TransactionGroup
      |> where([g], g.user_id == ^scope.user.id)
      |> Repo.exists?()

    unless has_groups? do
      for name <- @default_groups do
        %TransactionGroup{user_id: scope.user.id}
        |> TransactionGroup.changeset(%{name: name})
        |> Repo.insert!()
      end
    end

    :ok
  end

  ## Rules

  @doc """
  Lists rules ordered by `position` (first-match-wins order) with their target
  group preloaded.
  """
  def list_rules(%Scope{} = scope) do
    Rule
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :position, asc: :id)
    |> preload(:group)
    |> Repo.all()
  end

  def get_rule!(%Scope{} = scope, id),
    do: Rule |> where(user_id: ^scope.user.id) |> preload(:group) |> Repo.get!(id)

  def change_rule(%Rule{} = rule, attrs \\ %{}), do: Rule.changeset(rule, attrs)

  @doc """
  Creates a rule and immediately applies it to all currently-uncategorized
  transactions. Returns `{:ok, %{rule: rule, applied: count}}` on success.

  New rules default to the end of the ordering (`position` = max + 1) unless
  the caller supplies an explicit position.
  """
  def create_rule(%Scope{} = scope, attrs) do
    attrs = put_default_position(scope, attrs)

    %Rule{user_id: scope.user.id}
    |> Rule.changeset(attrs)
    |> validate_own_rule_group(scope.user.id)
    |> Repo.insert()
    |> apply_on_ok()
  end

  @doc """
  Updates a rule and re-applies it to uncategorized transactions. Returns
  `{:ok, %{rule: rule, applied: count}}` on success.
  """
  def update_rule(%Rule{} = rule, attrs) do
    rule
    |> Rule.changeset(attrs)
    |> validate_own_rule_group(rule.user_id)
    |> Repo.update()
    |> apply_on_ok()
  end

  # A rule may only assign one of its owner's categories.
  defp validate_own_rule_group(changeset, user_id) do
    Ecto.Changeset.validate_change(changeset, :group_id, fn _, group_id ->
      if Repo.exists?(
           from(g in TransactionGroup, where: g.id == ^group_id and g.user_id == ^user_id)
         ),
         do: [],
         else: [group_id: "ist keine eigene Kategorie"]
    end)
  end

  def delete_rule(%Rule{} = rule), do: Repo.delete(rule)

  # On a successful insert/update, retroactively apply the rule to pending
  # transactions and bundle the affected count into the result.
  defp apply_on_ok({:ok, rule}) do
    rule = Repo.preload(rule, :group)
    applied = apply_rule_to_pending(rule)
    {:ok, %{rule: rule, applied: applied}}
  end

  defp apply_on_ok(other), do: other

  defp put_default_position(%Scope{} = scope, attrs) do
    if has_key_either?(attrs, :position) do
      attrs
    else
      max =
        from(r in Rule, where: r.user_id == ^scope.user.id)
        |> Repo.aggregate(:max, :position)

      next = (max || -1) + 1
      put_either(attrs, :position, next)
    end
  end

  defp has_key_either?(attrs, key),
    do: Map.has_key?(attrs, key) or Map.has_key?(attrs, to_string(key))

  defp put_either(attrs, key, value) do
    string_keys? = attrs |> Map.keys() |> Enum.any?(&is_binary/1)
    Map.put(attrs, (string_keys? && to_string(key)) || key, value)
  end

  @doc """
  Applies `rule` to every uncategorized transaction (`group_id IS NULL`) whose
  expression it matches: assigns the group and merges the rule's tags.

  Scoped to pending transactions only — already-categorized bookings are
  intentionally left untouched. Returns the number of transactions
  changed and broadcasts one `{:transactions_bulk_updated, n}` when n > 0.
  """
  def apply_rule_to_pending(%Rule{active: false}), do: 0

  def apply_rule_to_pending(%Rule{} = rule) do
    rule = Rule.compile(rule)

    applied =
      list_pending_for(rule.user_id)
      |> Enum.filter(&Rule.matches?(rule, &1))
      |> Enum.reduce(0, fn transaction, acc ->
        case apply_rule(transaction, rule) do
          :ok -> acc + 1
          :skip -> acc
        end
      end)

    if applied > 0, do: broadcast(rule.user_id, {:transactions_bulk_updated, applied})
    applied
  end

  # Pending (uncategorized) transactions for a single user, oldest first. The
  # account is preloaded for `local_account:` rule terms.
  defp list_pending_for(user_id) do
    Transaction
    |> where([t], t.user_id == ^user_id)
    |> queued_for_classification()
    |> order_by(asc: :id)
    |> preload(:account)
    |> Repo.all()
  end

  @doc """
  Applies *all* active rules (in first-match-wins order) to every uncategorized
  transaction (`group_id IS NULL`). For each booking the first matching rule
  wins; bookings that match no rule are left pending.

  Already-categorized bookings are intentionally untouched. Returns the number
  of transactions changed and broadcasts one `{:transactions_bulk_updated, n}`
  when n > 0.
  """
  def apply_rules_to_pending(%Scope{} = scope) do
    rules = active_rules(scope.user.id)

    applied =
      list_pending_for(scope.user.id)
      |> Enum.reduce(0, fn transaction, acc ->
        case Enum.find(rules, &Rule.matches?(&1, transaction)) do
          %Rule{} = rule ->
            case apply_rule(transaction, rule) do
              :ok -> acc + 1
              :skip -> acc
            end

          nil ->
            acc
        end
      end)

    if applied > 0, do: broadcast(scope.user.id, {:transactions_bulk_updated, applied})
    applied
  end

  @doc """
  Applies all active rules (first-match-wins) to *every* transaction, including
  already-categorized and manually categorized ones. Split parents and parts are
  left untouched — a split is a manual allocation and rules must not overwrite
  it.

  Returns the number of transactions changed; broadcasts one
  `{:transactions_bulk_updated, n}` when n > 0.
  """
  def apply_rules_to_all(%Scope{} = scope) do
    rules = active_rules(scope.user.id)

    applied =
      Transaction
      |> where(user_id: ^scope.user.id, splitted: 0)
      |> preload(:account)
      |> Repo.all()
      |> Enum.reduce(0, fn transaction, acc ->
        with %Rule{} = rule <- Enum.find(rules, &Rule.matches?(&1, transaction)),
             :ok <- apply_rule(transaction, rule) do
          acc + 1
        else
          _ -> acc
        end
      end)

    if applied > 0, do: broadcast(scope.user.id, {:transactions_bulk_updated, applied})
    applied
  end

  @doc """
  Previews a rule expression without saving it: returns
  `{:ok, %{count: n, sample: [transaction]}}` with the number of the user's
  transactions it matches and the most recent `limit` of them, or
  `{:error, message}` when the expression does not parse.
  """
  def preview_rule(%Scope{} = scope, source, limit \\ 8) when is_binary(source) do
    with {:ok, ast} <- Rule.Expression.parse(source) do
      matches =
        Transaction
        |> where(user_id: ^scope.user.id, splitted: 0)
        |> order_by(desc: :booking_date, desc: :id)
        |> preload([:account, :group])
        |> Repo.all()
        |> Enum.filter(&Rule.Expression.matches?(ast, &1))

      {:ok, %{count: length(matches), sample: Enum.take(matches, limit)}}
    end
  end

  @doc """
  Moves a rule up or down in the first-match-wins ordering by swapping its
  `position` with the adjacent rule. `direction` is `:up` or `:down`. No-op at
  the boundaries.
  """
  def move_rule(%Scope{} = scope, %Rule{} = rule, direction) when direction in [:up, :down] do
    rules = list_rules(scope)
    index = Enum.find_index(rules, &(&1.id == rule.id))
    swap_index = if direction == :up, do: index - 1, else: index + 1

    case Enum.at(rules, swap_index) do
      nil ->
        {:ok, rule}

      %Rule{} = neighbour ->
        Repo.transaction(fn ->
          {:ok, _} = update_position(rule, neighbour.position)
          {:ok, _} = update_position(neighbour, rule.position)
        end)

        {:ok, get_rule!(scope, rule.id)}
    end
  end

  defp update_position(%Rule{} = rule, position) do
    rule |> Ecto.Changeset.change(position: position) |> Repo.update()
  end
end
