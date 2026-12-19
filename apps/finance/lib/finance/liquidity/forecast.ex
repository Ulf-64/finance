defmodule Finance.Liquidity.Forecast do
  @moduledoc """
  Projects the cash balance forward from known recurring payments.

  Every other analysis in this app looks backwards — what did I spend, which
  category grew, which price moved. This one answers the question that
  actually changes behaviour: *how low does it get before the next salary
  arrives?*

  Pure: takes the opening balance and a list of recurring items, returns the
  projected balance for every day of the horizon plus the individual events
  behind it. `Finance.Liquidity` assembles the inputs.

  ## Ordering within a day

  Expenses are applied before income on the same date. Banks don't guarantee
  an order and we can't know it, so the projection takes the pessimistic
  reading — a low point that only appears if rent clears before the salary is
  a low point worth knowing about.

  ## Overdue items

  A due date that already passed but hasn't shown up in the data (the user
  imports irregularly, so the balance is only as fresh as the last CSV) is
  folded onto the first day of the horizon and flagged `overdue: true`. The
  money is expected to leave either way; pretending it already did would
  overstate the balance for the rest of the window.

  Items more than one full interval overdue are dropped entirely — that
  series has ended (a cancelled contract, a moved-away landlord) and
  projecting it forward would invent payments that never come.
  """

  @typedoc """
  One payment series. `amount` is signed the way bookings are: negative for
  expenses, positive for income. `:until` caps a series (a standing order
  with an end date); `:anchor` is the start of the schedule `next_due` lies
  on, so a series due on the 31st returns to it after a short month; `:once`
  uses `next_due` as the single date.
  """
  @type item :: %{
          optional(:until) => Date.t() | nil,
          optional(:anchor) => Date.t() | nil,
          label: String.t(),
          amount: Decimal.t(),
          cadence: cadence(),
          next_due: Date.t(),
          source: source()
        }

  @type cadence ::
          :once | :weekly | :biweekly | :monthly | :quarterly | :semi_annual | :annual
  @type source :: :contract | :subscription | :standing_order | :variable | :scenario

  @type event :: %{
          date: Date.t(),
          due_date: Date.t(),
          label: String.t(),
          amount: Decimal.t(),
          cadence: cadence(),
          source: source(),
          overdue: boolean(),
          balance_after: Decimal.t()
        }

  @type point :: %{date: Date.t(), balance: Decimal.t()}

  @type t :: %{
          start_date: Date.t(),
          end_date: Date.t(),
          opening_balance: Decimal.t(),
          closing_balance: Decimal.t(),
          events: [event()],
          daily: [point()],
          low_point: point(),
          total_income: Decimal.t(),
          total_expenses: Decimal.t()
        }

  @doc """
  Projects `opening_balance` forward over `horizon_days` starting at
  `start_date` (inclusive).

  `low_point` is the lowest projected balance in the window, earliest date
  wins on ties. With no events it equals the opening balance on day one, so
  callers never have to handle a `nil`.
  """
  @spec project([item()], Decimal.t(), Date.t(), pos_integer()) :: t()
  def project(items, %Decimal{} = opening_balance, %Date{} = start_date, horizon_days)
      when is_list(items) and is_integer(horizon_days) and horizon_days > 0 do
    end_date = Date.add(start_date, horizon_days - 1)

    {events, closing_balance} =
      items
      |> Enum.reject(&stale?(&1, start_date))
      |> Enum.flat_map(&occurrences(&1, start_date, end_date))
      |> Enum.sort_by(&{Date.to_erl(&1.date), direction_rank(&1.amount)})
      |> with_running_balance(opening_balance)

    daily = daily_balances(events, opening_balance, start_date, end_date)

    %{
      start_date: start_date,
      end_date: end_date,
      opening_balance: opening_balance,
      closing_balance: closing_balance,
      events: events,
      daily: daily,
      low_point: Enum.min_by(daily, &Decimal.to_float(&1.balance)),
      total_income: sum_where(events, &(not Decimal.negative?(&1))),
      total_expenses: sum_where(events, &Decimal.negative?/1)
    }
  end

  @doc """
  The next due date after `last_seen` for a series with `cadence`.

  Callers that already know the next date (the subscription detector computes
  one) don't need this; contracts only carry their bookings, so the context
  derives it here to keep the interval arithmetic in one place.
  """
  @spec next_due(Date.t(), cadence()) :: Date.t()
  def next_due(%Date{} = last_seen, cadence), do: advance(last_seen, cadence)

  # A series whose *second* due date is also in the past has stopped: we'd be
  # projecting at least two missed payments, which no live subscription
  # survives (the detector marks those cancelled at 1.5 intervals). Dropping
  # them here also bounds `occurrences/3` to a single overdue event, so a
  # contract abandoned three years ago can't emit 36 of them.
  #
  # A one-off has no interval to be stale on; `occurrences/3` drops it when
  # its date lies outside the window.
  defp stale?(%{cadence: :once}, _start_date), do: false

  defp stale?(%{next_due: next_due, cadence: cadence}, start_date),
    do: Date.before?(advance(next_due, cadence), start_date)

  defp occurrences(%{cadence: :once} = item, start_date, end_date) do
    due_date = item.next_due

    cond do
      Date.before?(due_date, start_date) -> []
      Date.after?(due_date, end_date) -> []
      true -> [event(item, due_date, due_date, false)]
    end
  end

  # Occurrences are counted from the first due date rather than from the
  # previous one, so the day of month survives a short month: rent due on the
  # 31st falls on 30 September and back on 31 October. Chaining
  # `Date.shift(month: 1)` would clamp once and then keep the 30th forever.
  #
  # `:anchor` is the first date of that schedule when the caller knows it
  # (standing orders): their `next_due` may already be a clamped 30th.
  defp occurrences(item, start_date, end_date) do
    anchor = Map.get(item, :anchor) || item.next_due

    0
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&shift(anchor, item.cadence, &1))
    |> Stream.drop_while(&Date.before?(&1, item.next_due))
    |> Stream.take_while(&within?(&1, end_date, item))
    |> Enum.map(fn due_date ->
      overdue? = Date.before?(due_date, start_date)
      date = if overdue?, do: start_date, else: due_date

      event(item, date, due_date, overdue?)
    end)
  end

  # `:until` is only set by callers that know a series ends (standing orders);
  # the others run open-ended.
  defp within?(date, end_date, item) do
    until = Map.get(item, :until)

    not Date.after?(date, end_date) and (is_nil(until) or not Date.after?(date, until))
  end

  defp event(item, date, due_date, overdue?) do
    %{
      date: date,
      due_date: due_date,
      label: item.label,
      amount: item.amount,
      cadence: item.cadence,
      source: item.source,
      overdue: overdue?
    }
  end

  defp advance(date, cadence), do: shift(date, cadence, 1)

  # `Date.shift/2` clamps to the end of the month, so a date on the 31st lands
  # on the 30th in November instead of overflowing into December.
  defp shift(date, :weekly, n), do: Date.add(date, 7 * n)
  defp shift(date, :biweekly, n), do: Date.add(date, 14 * n)
  defp shift(date, :monthly, n), do: Date.shift(date, month: n)
  defp shift(date, :quarterly, n), do: Date.shift(date, month: 3 * n)
  defp shift(date, :semi_annual, n), do: Date.shift(date, month: 6 * n)
  defp shift(date, :annual, n), do: Date.shift(date, year: n)

  defp direction_rank(%Decimal{} = amount), do: if(Decimal.negative?(amount), do: 0, else: 1)

  defp with_running_balance(events, opening_balance) do
    Enum.map_reduce(events, opening_balance, fn event, balance ->
      balance = Decimal.add(balance, event.amount)
      {Map.put(event, :balance_after, balance), balance}
    end)
  end

  defp daily_balances(events, opening_balance, start_date, end_date) do
    by_date = Enum.group_by(events, & &1.date)

    start_date
    |> Date.range(end_date)
    |> Enum.map_reduce(opening_balance, fn date, balance ->
      balance =
        by_date
        |> Map.get(date, [])
        |> Enum.reduce(balance, &Decimal.add(&2, &1.amount))

      {%{date: date, balance: balance}, balance}
    end)
    |> elem(0)
  end

  defp sum_where(events, predicate) do
    events
    |> Enum.map(& &1.amount)
    |> Enum.filter(predicate)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end
end
