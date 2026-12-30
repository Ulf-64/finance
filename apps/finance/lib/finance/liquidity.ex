defmodule Finance.Liquidity do
  @moduledoc """
  Forward-looking cash view: what the account balance does over the coming
  weeks once the known recurring payments have run.

  Assembles the inputs for `Finance.Liquidity.Forecast` from four places:

    * **Opening balance** — the same `current_balance` the accounts page
      shows (manually kept Saldo carried forward by later bookings), in the
      forecast's own currency. Cash only; depots are wealth, not liquidity,
      and selling shares to make rent is not a plan the forecast should
      quietly assume.
    * **Contracts** — curated series. They win over detection: the user told
      us these belong together, and `Finance.Contract` exists precisely
      because the counterparty text is too noisy to group automatically.
    * **Standing orders** — payments the user scheduled here but that the
      bank hasn't booked yet. Without them the forecast would look too good
      right before a scheduled transfer leaves the account.
    * **Detected subscriptions** — everything recurring the user hasn't
      curated, minus the counterparties a contract or standing order already
      claims. Without that subtraction an insurance premium curated as a
      contract *and* picked up by the detector would be deducted twice.
    * **Variable spending** — the median of the last complete months'
      non-recurring expenses. Recurring payments alone would make every
      projection too optimistic: groceries, fuel and repairs don't show up
      as a subscription. Bookings tagged `einmalig` are left out: the user
      knows a dentist bill or a tax back payment won't repeat.

  Contracts are only usable once the analysis agent has filled in `cadence`
  and `latest_amount`; a contract still queued for analysis contributes
  nothing this run and appears in the next one.

  `scenario/3` runs the same inputs through `Finance.Liquidity.Scenario` to
  compare a what-if against the unchanged projection.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Contract
  alias Finance.Contracts
  alias Finance.Liquidity.Forecast
  alias Finance.Liquidity.Scenario
  alias Finance.Repo
  alias Finance.StandingOrders
  alias Finance.Transaction
  alias Finance.Transactions
  alias Finance.Transactions.SubscriptionDetector

  @default_horizon_days 90
  @horizon_options [30, 60, 90, 365]

  # Variable spending is estimated from complete months only: the current one
  # is still in progress and would drag the median down.
  @variable_months 3
  @variable_min_months 2

  # Tag the user puts on a booking that won't repeat, so it stays out of the
  # variable-spend estimate.
  @one_off_tag "einmalig"

  # `Finance.Contract` persists the cadence as a string. Mapped explicitly
  # rather than via `String.to_existing_atom/1` so a stale or hand-edited
  # value drops the contract from the forecast instead of raising.
  @cadences %{
    "biweekly" => :biweekly,
    "monthly" => :monthly,
    "quarterly" => :quarterly,
    "semi_annual" => :semi_annual,
    "annual" => :annual
  }

  @order_cadences %{
    "weekly" => :weekly,
    "monthly" => :monthly,
    "quarterly" => :quarterly,
    "half_yearly" => :semi_annual,
    "yearly" => :annual
  }

  @doc "Horizons offered in the UI, in days."
  @spec horizon_options() :: [pos_integer()]
  def horizon_options, do: @horizon_options

  @doc "Default horizon in days."
  @spec default_horizon_days() :: pos_integer()
  def default_horizon_days, do: @default_horizon_days

  @doc """
  Projects the user's cash balance forward.

  Options:
    * `:horizon_days` — length of the window, defaults to
      `default_horizon_days/0`.
    * `:today` — start of the window. Defaults to `Date.utc_today/0`; tests
      pass it explicitly so they don't drift with wall-clock time.
  """
  @spec forecast(Scope.t(), keyword()) :: Forecast.t()
  def forecast(%Scope{} = scope, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    horizon_days = Keyword.get(opts, :horizon_days, @default_horizon_days)
    currency = Keyword.get(opts, :currency, "EUR")

    {items, opening, _variable} = inputs(scope, today, currency)

    Forecast.project(items, opening, today, horizon_days)
  end

  @doc """
  The same projection with a what-if applied — see
  `Finance.Liquidity.Scenario`. Returns both runs plus the differences.
  """
  @spec scenario(Scope.t(), Scenario.adjustments(), keyword()) :: Scenario.t()
  def scenario(%Scope{} = scope, %{} = adjustments, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    horizon_days = Keyword.get(opts, :horizon_days, @default_horizon_days)
    currency = Keyword.get(opts, :currency, "EUR")

    {items, opening, _variable} = inputs(scope, today, currency)

    Scenario.compare(items, opening, today, horizon_days, adjustments)
  end

  @doc """
  Everything the liquidity page shows, from a single pass over the inputs:
  the forecast, the variable-spend estimate and — when `:adjustments` holds
  an active what-if — the scenario comparison.

  `forecast/2`, `variable_spend/2` and `scenario/3` each re-detect the
  recurring series; calling them one after another would run the detection
  over all bookings up to three times per page load.

  Takes the options of `forecast/2` plus `:adjustments`
  (`t:Finance.Liquidity.Scenario.adjustments/0`).
  """
  @spec overview(Scope.t(), keyword()) :: %{
          forecast: Forecast.t(),
          variable: map() | nil,
          scenario: Scenario.t() | nil
        }
  def overview(%Scope{} = scope, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    horizon_days = Keyword.get(opts, :horizon_days, @default_horizon_days)
    currency = Keyword.get(opts, :currency, "EUR")
    adjustments = Keyword.get(opts, :adjustments)

    {items, opening, variable} = inputs(scope, today, currency)

    scenario =
      if adjustments && Scenario.active?(adjustments),
        do: Scenario.compare(items, opening, today, horizon_days, adjustments)

    forecast =
      if scenario,
        do: scenario.baseline,
        else: Forecast.project(items, opening, today, horizon_days)

    %{forecast: forecast, variable: variable, scenario: scenario}
  end

  @doc """
  The projected point for `date`, or `nil` when `date` lies outside the
  forecast window. The dashboard uses it for the expected balance at the end
  of the month.
  """
  @spec balance_on(Forecast.t(), Date.t()) :: Forecast.point() | nil
  def balance_on(%{daily: daily}, %Date{} = date), do: Enum.find(daily, &(&1.date == date))

  @doc """
  True when the projected trough falls below `threshold` and the forecast
  talks about real money (some balance or some expected booking). Used by the
  dashboard and the push alert so both agree on what "tight" means.
  """
  @spec tight?(Forecast.t(), Decimal.t()) :: boolean()
  def tight?(%{} = forecast, %Decimal{} = threshold) do
    not (forecast.events == [] and Decimal.equal?(forecast.opening_balance, 0)) and
      Decimal.lt?(forecast.low_point.balance, threshold)
  end

  @doc """
  Total cash across all open accounts in `currency` — the forecast's starting
  point. Closed accounts are excluded; their balances no longer belong to
  current wealth. Amounts are never converted (SPECIFICATION.md §6.11), so a
  forecast is always expressed in a single currency.
  """
  @spec opening_balance(Scope.t(), String.t()) :: Decimal.t()
  def opening_balance(%Scope{} = scope, currency \\ "EUR") do
    scope
    |> Accounts.list_accounts()
    |> Enum.reject(& &1.closed)
    |> Enum.filter(&(Finance.Money.default_currency(&1.currency) == currency))
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.current_balance))
  end

  @doc """
  Every recurring series the forecast knows about: curated contracts first,
  then standing orders, then detected subscriptions whose counterparty
  neither of the other two claims. Series are taken from bookings in
  `:currency` (default EUR) only.
  """
  @spec recurring_items(Scope.t(), keyword()) :: [Forecast.item()]
  def recurring_items(%Scope{} = scope, opts \\ []) do
    currency = Keyword.get(opts, :currency, "EUR")

    scope
    |> recurring_data(currency)
    |> Map.fetch!(:items)
  end

  @doc """
  Average monthly spending that is not part of a known recurring series.

  Based on the median of the last three complete months; returns `nil` when
  fewer than two months contain expenses. The median keeps a single car
  repair from inflating the estimate, and `:variance_pct` says how much the
  months actually differed — the UI shows both so the number isn't mistaken
  for a guarantee.

  Bookings tagged `einmalig` (case-insensitive) don't count: the median only
  drops a whole unusual month, not a one-off booking inside a typical one.
  Neither do bookings in a transfer category (`TransactionGroup.transfer`).

  `:categories` breaks the estimate down by category: the category totals of
  the median month (averaged over the two middle months when the count is
  even), largest first, each as `:monthly` and `:weekly` amount. `:name` is
  `nil` for uncategorised bookings.

  `:excluded` takes the counterparty keys the caller already accounted for as
  recurring; the forecast passes its own set so the query doesn't have to
  re-detect the same subscriptions.
  """
  @spec variable_spend(Scope.t(), keyword()) :: map() | nil
  def variable_spend(%Scope{} = scope, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    currency = Keyword.get(opts, :currency, "EUR")

    excluded =
      case Keyword.get(opts, :excluded) do
        %MapSet{} = set -> set
        nil -> scope |> recurring_data(currency) |> Map.fetch!(:counterparties)
      end

    scope
    |> variable_monthly_totals(today, currency, excluded)
    |> summarise_variable()
  end

  defp inputs(scope, today, currency) do
    %{items: items, counterparties: claimed} = recurring_data(scope, currency)

    variable = variable_spend(scope, today: today, currency: currency, excluded: claimed)

    {items ++ variable_items(variable, today), opening_balance(scope, currency), variable}
  end

  defp recurring_data(scope, currency) do
    contract_entries =
      scope
      |> Contracts.list_contracts()
      |> Enum.flat_map(&contract_entry(&1, currency))

    # Only contracts that actually produced an item claim their counterparty.
    # One still awaiting analysis contributes nothing, so suppressing the
    # detected series too would leave a real payment out of the forecast
    # entirely — worse than the double-count we're guarding against.
    # Matched on the grouping key so a contract whose stored counterparty uses
    # one of the bank's spellings still suppresses the detected series.
    claimed = claim(MapSet.new(), contract_entries)

    order_entries = standing_order_entries(scope, currency)
    claimed = claim(claimed, order_entries)

    subscriptions = Transactions.detect_subscriptions(scope, currency: currency)
    subscription_entries = subscription_entries(subscriptions, claimed)

    # Cancelled series are claimed too, though they aren't projected: they
    # won't recur, so their last bookings in the estimate window must not
    # count as variable spending either.
    claimed = claim(claimed, subscriptions)

    # A direct debit series can hold older spellings of the creditor than its
    # label; without them those bookings would also count as variable spend.
    claimed =
      subscriptions
      |> Enum.flat_map(&Map.get(&1, :grouping_keys, []))
      |> Enum.reduce(claimed, &MapSet.put(&2, &1))

    items =
      Enum.map(contract_entries, & &1.item) ++
        Enum.map(order_entries, & &1.item) ++
        Enum.map(subscription_entries, & &1.item)

    %{items: items, counterparties: claimed}
  end

  defp claim(set, entries) do
    entries
    |> Enum.map(& &1.counterparty)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(set, fn counterparty, acc ->
      MapSet.put(acc, SubscriptionDetector.normalize_counterparty(counterparty))
    end)
  end

  defp contract_entry(%Contract{transactions: transactions} = contract, currency)
       when is_list(transactions) do
    cadence = Map.get(@cadences, contract.cadence)

    last_booking =
      transactions
      |> Enum.filter(&(Finance.Money.default_currency(&1.currency) == currency))
      |> List.last()

    if cadence && contract.latest_amount && last_booking do
      [
        %{
          counterparty: contract.counterparty,
          item: %{
            label: contract.name,
            amount: contract.latest_amount,
            cadence: cadence,
            next_due: Forecast.next_due(last_booking.booking_date, cadence),
            source: :contract,
            until: nil
          }
        }
      ]
    else
      []
    end
  end

  defp contract_entry(_contract, _currency), do: []

  # Standing orders are stored with a positive amount (the outbox sends them,
  # it doesn't book them), so the forecast entry is negated here.
  defp standing_order_entries(scope, currency) do
    scope
    |> StandingOrders.list()
    |> Enum.filter(& &1.active)
    |> Enum.filter(&(Finance.Money.default_currency(&1.currency) == currency))
    |> Enum.flat_map(fn order ->
      case Map.get(@order_cadences, order.interval) do
        nil ->
          []

        cadence ->
          [
            %{
              counterparty: order.creditor_name,
              item: %{
                label: order.creditor_name,
                amount: Decimal.negate(order.amount),
                cadence: cadence,
                next_due: order.next_due_on,
                anchor: order.anchor_on,
                source: :standing_order,
                until: order.end_on
              }
            }
          ]
      end
    end)
  end

  defp subscription_entries(subscriptions, claimed) do
    subscriptions
    |> Enum.filter(&(&1.status == :active))
    |> Enum.reject(
      &MapSet.member?(claimed, SubscriptionDetector.normalize_counterparty(&1.counterparty))
    )
    |> Enum.map(fn subscription ->
      %{
        counterparty: subscription.counterparty,
        item: %{
          label: subscription.counterparty,
          amount: subscription.median_amount,
          cadence: subscription.cadence,
          next_due: subscription.next_expected,
          source: :subscription,
          until: nil
        }
      }
    end)
  end

  ## Variable spending

  defp variable_items(nil, _today), do: []

  defp variable_items(variable, today) do
    # Spread over the weeks rather than charged in one go on the 1st: real
    # spending trickles out, and a lump sum would put the trough up to a
    # month's spending too low right after it.
    #
    # The rate is booked on Mondays, not every 7 days from today: a schedule
    # that moved with the start date would move the trough with it, and the
    # alert is keyed on the trough's date.
    weekly = variable.monthly |> weekly() |> Decimal.negate()

    first_monday = next_monday(today)

    # What's already spent this week sits in the opening balance; only the
    # days up to the first Monday are still to come.
    rest =
      weekly
      |> Decimal.mult(Date.diff(first_monday, today))
      |> Decimal.div(7)
      |> Decimal.round(2)

    current =
      if Decimal.equal?(rest, 0) do
        []
      else
        [
          %{
            label: "Variable Ausgaben (Rest der Woche)",
            amount: rest,
            cadence: :once,
            next_due: today,
            source: :variable,
            until: nil
          }
        ]
      end

    current ++
      [
        %{
          label: "Variable Ausgaben (Ø pro Woche)",
          amount: Decimal.round(weekly, 2),
          cadence: :weekly,
          next_due: first_monday,
          source: :variable,
          until: nil
        }
      ]
  end

  defp weekly(monthly), do: monthly |> Decimal.mult(12) |> Decimal.div(52)

  # `today` itself when it is a Monday.
  defp next_monday(today), do: Date.add(today, rem(8 - Date.day_of_week(today), 7))

  defp variable_monthly_totals(scope, today, currency, excluded) do
    {first, last} = complete_month_window(today, @variable_months)

    Transaction
    |> join(:left, [t], g in assoc(t, :group))
    |> where(
      [t],
      t.user_id == ^scope.user.id and t.splitted != 1 and t.amount < 0 and
        t.booking_date >= ^first and t.booking_date <= ^last
    )
    # Transfer categories move money between own accounts or assets (savings,
    # ETF, Bitcoin): neither income nor spending, same as in the reports.
    |> where([_t, g], is_nil(g.id) or g.transfer == false)
    |> filter_currency(currency)
    |> select([t, g], %{
      booking_date: t.booking_date,
      amount: t.amount,
      payee: t.payee,
      merchant: t.merchant,
      payer: t.payer,
      iban: t.iban,
      tags: t.tags,
      category: g.name
    })
    |> Repo.all()
    |> Enum.reject(&one_off?/1)
    |> Enum.reject(&MapSet.member?(excluded, SubscriptionDetector.grouping_key(&1)))
    |> Enum.reject(&SubscriptionDetector.self_transfer?/1)
    |> Enum.group_by(&{&1.booking_date.year, &1.booking_date.month})
    |> Enum.map(fn {_month, rows} ->
      %{
        total: rows |> Enum.map(&Decimal.abs(&1.amount)) |> sum(),
        categories:
          rows
          |> Enum.group_by(& &1.category, &Decimal.abs(&1.amount))
          |> Map.new(fn {name, amounts} -> {name, sum(amounts)} end)
      }
    end)
  end

  defp one_off?(%{tags: tags}) do
    tags |> List.wrap() |> Enum.any?(&(String.downcase(&1) == @one_off_tag))
  end

  defp complete_month_window(today, months) do
    last = today |> Date.beginning_of_month() |> Date.add(-1)
    first = last |> Date.beginning_of_month() |> Date.shift(month: -(months - 1))

    {first, last}
  end

  defp summarise_variable(months) when length(months) < @variable_min_months, do: nil

  defp summarise_variable(months) do
    totals = Enum.map(months, & &1.total)
    monthly = median(totals)

    if Decimal.equal?(monthly, 0) do
      nil
    else
      lowest = Enum.min(totals, Decimal)
      highest = Enum.max(totals, Decimal)

      %{
        monthly: Decimal.round(monthly, 2),
        months: length(totals),
        lowest: Decimal.round(lowest, 2),
        highest: Decimal.round(highest, 2),
        variance_pct: variance_pct(monthly, lowest, highest),
        categories: median_categories(months)
      }
    end
  end

  # Same months the median picks: the middle one, or the average of the two
  # middle ones. So the categories add up to the monthly estimate.
  defp median_categories(months) do
    sorted = Enum.sort_by(months, & &1.total, Decimal)
    count = length(sorted)

    middle =
      if rem(count, 2) == 1,
        do: [Enum.at(sorted, div(count, 2))],
        else: Enum.slice(sorted, div(count, 2) - 1, 2)

    middle
    |> Enum.flat_map(&Map.to_list(&1.categories))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {name, amounts} ->
      monthly = amounts |> sum() |> Decimal.div(length(middle))

      %{
        name: name,
        monthly: Decimal.round(monthly, 2),
        weekly: monthly |> weekly() |> Decimal.round(2)
      }
    end)
    |> Enum.sort_by(& &1.monthly, {:desc, Decimal})
  end

  # Largest deviation from the median, as a share of it. That's what a user
  # reads as "my monthly spending swings by about ±X %".
  defp variance_pct(monthly, lowest, highest) do
    deviation =
      [Decimal.sub(monthly, lowest), Decimal.sub(highest, monthly)]
      |> Enum.map(&Decimal.abs/1)
      |> Enum.max(Decimal)

    deviation
    |> Decimal.div(monthly)
    |> Decimal.mult(100)
    |> Decimal.to_float()
    |> Float.round(1)
  end

  defp median(values) do
    sorted = Enum.sort(values, &(Decimal.compare(&1, &2) != :gt))
    count = length(sorted)

    if rem(count, 2) == 1 do
      Enum.at(sorted, div(count, 2))
    else
      [a, b] = Enum.slice(sorted, div(count, 2) - 1, 2)
      a |> Decimal.add(b) |> Decimal.div(Decimal.new(2))
    end
  end

  defp sum(values), do: Enum.reduce(values, Decimal.new(0), &Decimal.add/2)

  # Same rule as `Finance.Transactions`: rows imported before the currency
  # field existed have no code and count as EUR.
  defp filter_currency(query, "EUR"),
    do: where(query, [t], is_nil(t.currency) or t.currency == "EUR")

  defp filter_currency(query, currency) when is_binary(currency),
    do: where(query, [t], t.currency == ^currency)
end
