defmodule Finance.Transactions.MatchDetector do
  @moduledoc """
  Proposes pairs of bookings that are either a duplicate or a refund of an
  earlier expense.

  Detection is pure: pass booking-like maps (needs `:id`, `:booking_date`,
  `:amount`, `:payee`, `:payer`, `:purpose`), get back the candidates. The
  user decides what to do with them; decisions are stored by
  `Finance.Transactions.confirm_match/2` and `dismiss_match/2`. Pairs passed
  as `:exclude` (`{smaller_id, larger_id}` tuples, i.e. already decided) are
  skipped *before* choosing, so dismissing a proposal lets the next-best one
  surface instead of hiding it.

  Transfers between the user's own accounts are ignored: a repeated savings
  transfer is not a duplicate charge, and money moved back is not a refund.

  ## Duplicates

  Two bookings of the same counterparty, same direction, exactly the same
  amount and at most 3 days apart. The import already rejects rows that are
  identical down to the purpose text on the same day; this catches the rest —
  the same charge booked twice with a different text, on different accounts,
  or shifted by a weekend.

  Each booking is paired only with its nearest earlier match. When three or
  more bookings of that amount fall into the window around a pair, it is a
  habit (the daily coffee, a commuter ticket), not a duplicate, and nothing
  is proposed.

  ## Refunds

  An incoming booking that pays back an earlier expense of the same
  counterparty: at most 120 days later, never larger than the expense, and at
  least 5 % of it. Partial refunds (a merchant reimbursing 40 of 100) are
  listed as well. For each incoming booking only the most plausible expense
  is proposed: an exact amount match wins over a partial one, then the
  smallest date gap.

  Because both checks work on `SubscriptionDetector.grouping_key/1`, they use
  the same counterparty identity as subscription detection — bank spelling
  differences in case and whitespace do not split a pair.
  """

  alias Finance.Transactions.SubscriptionDetector

  @duplicate_window_days 3
  @refund_window_days 120
  @refund_min_ratio 0.05

  @type candidate :: %{
          kind: :duplicate | :refund,
          transaction: map(),
          match: map(),
          day_gap: non_neg_integer(),
          amount: Decimal.t()
        }

  @spec detect([map()], keyword()) :: %{duplicates: [candidate()], refunds: [candidate()]}
  def detect(transactions, opts \\ []) when is_list(transactions) do
    exclude = Keyword.get(opts, :exclude, MapSet.new())

    groups =
      transactions
      |> Enum.filter(&detectable?/1)
      |> Enum.group_by(&SubscriptionDetector.grouping_key/1)

    duplicates =
      groups
      |> Enum.flat_map(fn {_key, group} -> duplicate_pairs(group, exclude) end)
      |> Enum.sort_by(& &1.day_gap)

    refunds =
      groups
      |> Enum.flat_map(fn {_key, group} -> best_refund_candidates(group, exclude) end)
      |> Enum.sort_by(fn candidate -> {refund_rank(candidate), candidate.day_gap} end)

    %{duplicates: duplicates, refunds: refunds}
  end

  defp detectable?(tx) do
    match?(%Date{}, Map.get(tx, :booking_date)) and match?(%Decimal{}, Map.get(tx, :amount)) and
      Map.get(tx, :splitted) != 1 and SubscriptionDetector.grouping_key(tx) != nil and
      not SubscriptionDetector.self_transfer?(tx)
  end

  defp excluded?(exclude, a, b) do
    pair = if a.id < b.id, do: {a.id, b.id}, else: {b.id, a.id}
    MapSet.member?(exclude, pair)
  end

  ## Duplicates

  defp duplicate_pairs(group, exclude) do
    sorted = sort_by_date(group)

    sorted
    |> Enum.with_index()
    |> Enum.flat_map(fn {b, index} ->
      a =
        sorted
        |> Enum.take(index)
        |> Enum.reverse()
        |> Enum.take_while(
          &(Date.diff(b.booking_date, &1.booking_date) <= @duplicate_window_days)
        )
        |> Enum.find(&(duplicate?(&1, b) and not excluded?(exclude, &1, b)))

      if a && not habitual?(a, b, sorted) do
        [
          %{
            kind: :duplicate,
            transaction: a,
            match: b,
            day_gap: Date.diff(b.booking_date, a.booking_date),
            amount: Decimal.abs(a.amount)
          }
        ]
      else
        []
      end
    end)
  end

  defp duplicate?(a, b) do
    same_amount?(a, b) and not same_split_family?(a, b)
  end

  defp same_amount?(a, b) do
    same_direction?(a, b) and Decimal.equal?(Decimal.abs(a.amount), Decimal.abs(b.amount))
  end

  # A real double charge is two bookings; a third one of the same amount
  # close by means the user simply buys this regularly.
  defp habitual?(a, b, sorted) do
    from = Date.add(a.booking_date, -@duplicate_window_days)
    to = Date.add(b.booking_date, @duplicate_window_days)

    Enum.count(sorted, fn tx ->
      same_amount?(tx, a) and Date.compare(tx.booking_date, from) != :lt and
        Date.compare(tx.booking_date, to) != :gt
    end) > 2
  end

  defp same_direction?(a, b), do: Decimal.negative?(a.amount) == Decimal.negative?(b.amount)

  # Two parts of the same split are one booking partitioned into categories,
  # not two charges. A part and a regular booking are unrelated rows and may
  # legitimately be flagged.
  defp same_split_family?(a, b) do
    split_key = Map.get(a, :split_key)
    is_integer(split_key) and split_key == Map.get(b, :split_key)
  end

  ## Refunds

  defp best_refund_candidates(group, exclude) do
    {expenses, incomes} = Enum.split_with(group, &Decimal.negative?(&1.amount))

    incomes
    |> Enum.map(fn income ->
      expenses
      |> Enum.reject(&excluded?(exclude, &1, income))
      |> Enum.flat_map(fn expense -> List.wrap(refund_candidate(expense, income)) end)
      |> Enum.sort_by(fn candidate -> {refund_rank(candidate), candidate.day_gap} end)
      |> List.first()
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp refund_candidate(expense, income) do
    gap = Date.diff(income.booking_date, expense.booking_date)
    expense_abs = Decimal.abs(expense.amount)
    income_abs = Decimal.abs(income.amount)

    cond do
      gap < 0 or gap > @refund_window_days ->
        nil

      Decimal.compare(income_abs, expense_abs) == :gt ->
        nil

      ratio(income_abs, expense_abs) < @refund_min_ratio ->
        nil

      same_split_family?(expense, income) ->
        nil

      true ->
        %{
          kind: :refund,
          transaction: expense,
          match: income,
          day_gap: gap,
          amount: income_abs
        }
    end
  end

  # Full reimbursements first, partial ones after — and within each group the
  # closest original.
  defp refund_rank(candidate) do
    if Decimal.equal?(candidate.amount, Decimal.abs(candidate.transaction.amount)),
      do: 0,
      else: 1
  end

  defp ratio(part, whole) do
    part |> Decimal.div(whole) |> Decimal.to_float()
  end

  # Dates compare structurally as terms (day before month), so the sort key is
  # the day number: chronological across month and year boundaries.
  defp sort_by_date(transactions) do
    Enum.sort_by(transactions, fn tx -> {Date.to_gregorian_days(tx.booking_date), tx.id} end)
  end
end
