defmodule Finance.Transactions.BookingAnomalyDetector do
  @moduledoc """
  Flags single bookings whose amount is far above what the same counterparty
  usually charges.

  `Finance.Transactions.AnomalyDetector` compares a whole category against its
  own monthly baseline. That catches "eating out got expensive", but not
  "the insurance premium doubled this month" — one booking inside a category
  whose monthly total barely moves.

  Detection is pure: pass booking-like maps (needs `:booking_date`, `:amount`,
  `:payee`, `:payer`, `:iban`), get back a sorted list of anomalies.

  ## Criteria

    * **Same counterparty** — grouped like subscriptions
      (`SubscriptionDetector.grouping_key/1`), so a bank rewriting the name's
      case does not split the history. Self-transfers between own accounts are
      ignored; a doubled transfer is a transfer, not an expense.
    * **History** — at least 3 earlier bookings of that counterparty.
    * **Upward deviation only** — the current booking must be at least 1.5×
      the historical median (2× for `:high`). A cheaper booking is not news.
    * **Materiality** — the absolute increase must exceed 20 (currency units),
      so a 5 € → 10 € charge does not raise an alert.
    * **Robustness** — when the history varies, the deviation must also be
      more than 3 MADs from the median. Without this, an irregular merchant
      would alert on every ordinary swing.
    * **Freshness** — only bookings in the last `:window_days` (default 90)
      before `:as_of` are considered. `:as_of` defaults to the newest booking
      across *all* counterparties, so a counterparty that stopped charging
      long ago does not keep its old spike "fresh".

  Only earlier bookings form the baseline, and a booking within 10 % of the
  previous charge at the same counterparty is treated as a continuation of
  the current level. So a permanently doubled premium is reported once — on
  the first booking at the new level — instead of every month until the
  median catches up. A second increase later is reported again.
  """

  alias Finance.Transactions.SubscriptionDetector

  @min_history 3
  @medium_ratio 1.5
  @high_ratio 2.0
  @min_delta_abs Decimal.new("20")
  @mad_threshold 3.0
  @window_days 90

  @type anomaly :: %{
          transaction: map(),
          counterparty: String.t(),
          amount: Decimal.t(),
          median_amount: Decimal.t(),
          delta_pct: float(),
          ratio: float(),
          occurrences: pos_integer(),
          severity: :high | :medium
        }

  @spec detect([map()], keyword()) :: [anomaly()]
  def detect(transactions, opts \\ []) when is_list(transactions) do
    window_days = Keyword.get(opts, :window_days, @window_days)
    detectable = Enum.filter(transactions, &detectable?/1)

    case Keyword.get_lazy(opts, :as_of, fn -> latest_date(detectable) end) do
      nil ->
        []

      as_of ->
        cutoff = Date.add(as_of, -window_days)

        detectable
        |> Enum.group_by(&SubscriptionDetector.grouping_key/1)
        |> Enum.flat_map(fn {_key, group} -> detect_in_group(group, cutoff) end)
        |> Enum.sort_by(&{severity_rank(&1.severity), -&1.delta_pct})
    end
  end

  defp latest_date([]), do: nil

  defp latest_date(transactions),
    do: transactions |> Enum.map(& &1.booking_date) |> Enum.max(Date)

  defp detectable?(tx) do
    booking_date = Map.get(tx, :booking_date)
    amount = Map.get(tx, :amount)

    match?(%Date{}, booking_date) and match?(%Decimal{}, amount) and
      Decimal.negative?(amount) and SubscriptionDetector.grouping_key(tx) != nil and
      not self_transfer?(tx)
  end

  defp self_transfer?(tx) do
    case SubscriptionDetector.counterparty(tx) do
      "Eigenkonto · " <> _ -> true
      _ -> false
    end
  end

  defp detect_in_group(group, cutoff) do
    sorted = Enum.sort_by(group, & &1.booking_date, Date)

    sorted
    |> Enum.with_index()
    |> Enum.flat_map(fn {transaction, index} ->
      previous = if index == 0, do: nil, else: Enum.at(sorted, index - 1)

      if index >= @min_history and
           Date.compare(transaction.booking_date, cutoff) != :lt and
           not continuation?(transaction, previous) do
        check(transaction, Enum.take(sorted, index))
      else
        []
      end
    end)
  end

  # A price level that stays put is one event, not one per booking. Comparing
  # to the immediately preceding charge catches that: the first booking at the
  # new level differs from the old one, every following one matches it.
  defp continuation?(_transaction, nil), do: false

  defp continuation?(transaction, previous) do
    previous_abs = Decimal.abs(previous.amount)

    if Decimal.equal?(previous_abs, 0) do
      false
    else
      deviation =
        transaction.amount
        |> Decimal.abs()
        |> Decimal.sub(previous_abs)
        |> Decimal.abs()
        |> Decimal.div(previous_abs)
        |> Decimal.to_float()

      deviation <= 0.1
    end
  end

  defp check(transaction, history) do
    amounts = Enum.map(history, &Decimal.abs(&1.amount))
    median = median_decimal(amounts)
    amount = Decimal.abs(transaction.amount)

    if Decimal.equal?(median, 0) do
      []
    else
      ratio = ratio(amount, median)
      delta = Decimal.sub(amount, median)

      if ratio >= @medium_ratio and Decimal.compare(delta, @min_delta_abs) != :lt and
           robust_delta?(delta, amounts, median) do
        [
          %{
            transaction: transaction,
            counterparty: SubscriptionDetector.counterparty(transaction),
            amount: amount,
            median_amount: Decimal.round(median, 2),
            delta_pct: Float.round((ratio - 1.0) * 100.0, 1),
            ratio: Float.round(ratio, 2),
            occurrences: length(history),
            severity: if(ratio >= @high_ratio, do: :high, else: :medium)
          }
        ]
      else
        []
      end
    end
  end

  # A history that never moves (MAD = 0) makes every increase beyond the
  # percentage gate meaningful; a history that swings a lot only counts when
  # the current value also stands out relative to that swing.
  defp robust_delta?(delta, amounts, median) do
    mad = mad_decimal(amounts, median)

    if Decimal.equal?(mad, 0) do
      true
    else
      Decimal.to_float(delta) > @mad_threshold * Decimal.to_float(mad)
    end
  end

  defp ratio(amount, median) do
    amount |> Decimal.div(median) |> Decimal.to_float()
  end

  defp median_decimal(decimals) do
    sorted = Enum.sort(decimals, fn a, b -> Decimal.compare(a, b) != :gt end)
    n = length(sorted)

    if rem(n, 2) == 1 do
      Enum.at(sorted, div(n, 2))
    else
      [a, b] = Enum.slice(sorted, div(n, 2) - 1, 2)
      a |> Decimal.add(b) |> Decimal.div(Decimal.new(2))
    end
  end

  defp mad_decimal(amounts, median) do
    amounts
    |> Enum.map(fn amount -> amount |> Decimal.sub(median) |> Decimal.abs() end)
    |> median_decimal()
  end

  defp severity_rank(:high), do: 0
  defp severity_rank(:medium), do: 1
end
