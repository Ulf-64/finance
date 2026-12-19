defmodule Finance.Reports do
  @moduledoc """
  Account balance reporting: opening/closing balances, income/expenses and a
  daily balance curve per account.

  The balance anchor is `accounts.balance` at `accounts.balance_date` (the same
  semantics as `Finance.Accounts.list_accounts/1`). Without a cutoff, the
  balance is treated as the opening balance before the first transaction.

  Manual support points (`Finance.BalanceCalibration`) override the computed
  balance at the end of their day; later days continue from there.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.BalanceCalibration
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.TransactionGroup

  @type point :: {Date.t(), Decimal.t()}
  @type row :: %{
          account: Account.t(),
          opening: Decimal.t(),
          closing: Decimal.t(),
          change: Decimal.t(),
          change_pct: Decimal.t() | nil,
          income: Decimal.t(),
          expenses: Decimal.t(),
          points: [point()]
        }

  @doc """
  Returns the report for `from..to` (inclusive). Dates are swapped if they are
  inverted. All amounts are returned as `Decimal`.

  Reports are per currency (SPECIFICATION.md §6.11.1): `:currency` restricts
  the accounts and their bookings to that currency. Without it every account
  is included; each row stays in its own account currency.
  """
  @spec account_balances(Scope.t(), Date.t(), Date.t(), keyword()) :: map()
  def account_balances(%Scope{} = scope, %Date{} = from, %Date{} = to, opts \\ []) do
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
    currency = opts[:currency]

    accounts =
      Account
      |> where(user_id: ^scope.user.id)
      |> filter_account_currency(currency)
      |> order_by(asc: :name)
      |> Repo.all()

    transactions_by_account = load_transactions(scope, to)
    calibrations_by_account = scope |> list_calibrations() |> Enum.group_by(& &1.account_id)

    rows =
      Enum.map(accounts, fn account ->
        account_row(
          account,
          Map.get(transactions_by_account, account.id, []),
          Map.get(calibrations_by_account, account.id, []),
          from,
          to
        )
      end)

    total_opening = sum_rows(rows, & &1.opening)
    total_closing = sum_rows(rows, & &1.closing)
    total_change = Decimal.sub(total_closing, total_opening)

    %{
      from: from,
      to: to,
      rows: rows,
      total_opening: total_opening,
      total_closing: total_closing,
      total_change: total_change,
      total_change_pct: change_pct(total_change, total_opening),
      total_income: sum_rows(rows, & &1.income),
      total_expenses: sum_rows(rows, & &1.expenses)
    }
  end

  @doc """
  Report for a single category over `from..to` (inclusive). Dates are swapped
  if they are inverted. Splits are attributed to their split category, while
  unsplit bookings count for their own category. All amounts are `Decimal`.

  The category's own currency is the report currency
  (SPECIFICATION.md §6.11.5): bookings in other currencies do not mix in.
  The monthly series is zero-filled so the chart has one bar per calendar
  month in the period.
  """
  @spec category_report(Scope.t(), integer(), Date.t(), Date.t()) :: map()
  def category_report(%Scope{} = scope, category_id, %Date{} = from, %Date{} = to) do
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}

    category =
      TransactionGroup
      |> where([g], g.user_id == ^scope.user.id)
      |> preload(:category_group)
      |> Repo.get!(category_id)

    currency = category.currency || "EUR"
    rows = category_transactions(scope, category_id, currency, from, to)
    totals = totals(rows)
    {prev_from, prev_to} = previous_period(from, to)
    prev_totals = totals(category_transactions(scope, category_id, currency, prev_from, prev_to))

    %{
      category: category,
      currency: currency,
      from: from,
      to: to,
      rows: rows,
      expenses: totals.expenses,
      income: totals.income,
      net: totals.net,
      count: length(rows),
      prev_from: prev_from,
      prev_to: prev_to,
      prev_expenses: prev_totals.expenses,
      prev_income: prev_totals.income,
      prev_net: prev_totals.net,
      series: monthly_series(rows, from, to)
    }
  end

  defp load_transactions(%Scope{} = scope, %Date{} = to) do
    Transaction
    |> join(:inner, [t], a in Account, on: a.id == t.account_id)
    |> where(
      [t, a],
      t.user_id == ^scope.user.id and t.splitted != 1 and not is_nil(t.account_id) and
        t.booking_date <= ^to and
        fragment("coalesce(?, 'EUR')", t.currency) == fragment("coalesce(?, 'EUR')", a.currency)
    )
    |> order_by(asc: :booking_date)
    |> Repo.all()
    |> Enum.group_by(& &1.account_id)
  end

  # Accounts keep exactly one currency (SPECIFICATION.md §6.11.1).
  defp filter_account_currency(query, nil), do: query

  defp filter_account_currency(query, currency),
    do: where(query, [a], fragment("coalesce(?, 'EUR')", a.currency) == ^currency)

  defp account_row(%Account{} = account, transactions, calibrations, from, to) do
    opening = balance_at(account, transactions, Date.add(from, -1), calibrations)
    closing = balance_at(account, transactions, to, calibrations)

    period_transactions =
      Enum.filter(transactions, fn t ->
        Date.compare(t.booking_date, from) != :lt and Date.compare(t.booking_date, to) != :gt
      end)

    income =
      Enum.reduce(period_transactions, Decimal.new(0), fn t, acc ->
        if Decimal.positive?(t.amount), do: Decimal.add(acc, t.amount), else: acc
      end)

    expenses =
      Enum.reduce(period_transactions, Decimal.new(0), fn t, acc ->
        if Decimal.negative?(t.amount), do: Decimal.sub(acc, t.amount), else: acc
      end)

    change = Decimal.sub(closing, opening)

    %{
      account: account,
      opening: opening,
      closing: closing,
      change: change,
      change_pct: change_pct(change, opening),
      income: income,
      expenses: expenses,
      points: daily_points(transactions, from, to, opening, anchors(account, calibrations))
    }
  end

  ## Calibration (manual support points)

  @doc "The user's support points, ordered by account and date."
  @spec list_calibrations(Scope.t()) :: [BalanceCalibration.t()]
  def list_calibrations(%Scope{} = scope) do
    BalanceCalibration
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :account_id, asc: :date)
    |> preload(:account)
    |> Repo.all()
  end

  @doc "Creates a support point on one of the user's accounts."
  def create_calibration(%Scope{} = scope, attrs) do
    %BalanceCalibration{user_id: scope.user.id}
    |> BalanceCalibration.changeset(attrs)
    |> validate_own_account(scope)
    |> Repo.insert()
  end

  def change_calibration(attrs \\ %{}),
    do: BalanceCalibration.changeset(%BalanceCalibration{}, attrs)

  def delete_calibration(%Scope{} = scope, id) do
    BalanceCalibration
    |> where(user_id: ^scope.user.id, id: ^id)
    |> Repo.delete_all()

    :ok
  end

  defp validate_own_account(changeset, scope) do
    Ecto.Changeset.validate_change(changeset, :account_id, fn :account_id, id ->
      if Repo.exists?(from(a in Account, where: a.id == ^id and a.user_id == ^scope.user.id)),
        do: [],
        else: [account_id: "ist kein eigenes Konto"]
    end)
  end

  # Fixed balances by date: the bank anchor plus the manual support points
  # (which win on the same day).
  defp anchors(%Account{balance: balance, balance_date: %Date{} = date}, calibrations)
       when not is_nil(balance),
       do: Map.merge(%{date => balance}, calibration_map(calibrations))

  defp anchors(_account, calibrations), do: calibration_map(calibrations)

  defp calibration_map(calibrations), do: Map.new(calibrations, &{&1.date, &1.balance})

  @doc """
  Balance of `account` at the end of `date` (inclusive), derived from the
  account's balance anchor and `transactions` (all of the account's
  transactions, at least up to `max(date, balance_date)`).

  With `calibrations`, the latest support point on or before `date` is the
  starting point instead (bank anchor and support points compete by date).
  Before the first support point the account's own anchor applies.
  """
  @spec balance_at(Account.t(), [Transaction.t()], Date.t(), [BalanceCalibration.t()]) ::
          Decimal.t()
  def balance_at(account, transactions, date, calibrations \\ [])

  def balance_at(account, transactions, date, [_ | _] = calibrations) do
    {before, later} =
      account
      |> anchors(calibrations)
      |> Enum.split_with(fn {anchor, _} -> Date.compare(anchor, date) != :gt end)

    cond do
      before != [] ->
        {anchor, balance} = Enum.max_by(before, &elem(&1, 0), Date)
        Decimal.add(balance, sum_between(transactions, anchor, date, :exclusive_left))

      # An undated balance is the opening balance, valid before any support point.
      account.balance != nil and account.balance_date == nil ->
        balance_at(account, transactions, date, [])

      true ->
        {anchor, balance} = Enum.min_by(later, &elem(&1, 0), Date)
        Decimal.sub(balance, sum_between(transactions, date, anchor, :exclusive_left))
    end
  end

  def balance_at(%Account{balance: nil}, _transactions, _date, []), do: Decimal.new(0)

  def balance_at(%Account{balance: balance, balance_date: nil}, transactions, date, []) do
    Decimal.add(balance, sum_until(transactions, date))
  end

  def balance_at(%Account{balance: balance, balance_date: anchor}, transactions, date, []) do
    cond do
      Date.compare(date, anchor) == :eq ->
        balance

      Date.compare(date, anchor) == :gt ->
        Decimal.add(balance, sum_between(transactions, anchor, date, :exclusive_left))

      true ->
        Decimal.sub(balance, sum_between(transactions, date, anchor, :exclusive_left))
    end
  end

  defp sum_until(transactions, date) do
    Enum.reduce(transactions, Decimal.new(0), fn t, acc ->
      if Date.compare(t.booking_date, date) != :gt, do: Decimal.add(acc, t.amount), else: acc
    end)
  end

  # Sums transactions in (from, to] so the anchor date itself is not counted.
  defp sum_between(transactions, from, to, :exclusive_left) do
    Enum.reduce(transactions, Decimal.new(0), fn t, acc ->
      if Date.compare(t.booking_date, from) == :gt and Date.compare(t.booking_date, to) != :gt do
        Decimal.add(acc, t.amount)
      else
        acc
      end
    end)
  end

  # Running balance per day. On an anchor day the curve is reset to the fixed
  # value, so a support point corrects everything after it.
  defp daily_points(transactions, from, to, opening, anchors) do
    by_date = Enum.group_by(transactions, & &1.booking_date, & &1.amount)

    Date.range(from, to)
    |> Enum.reduce({[], opening}, fn date, {points, balance} ->
      delta =
        by_date
        |> Map.get(date, [])
        |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

      balance = Map.get(anchors, date, Decimal.add(balance, delta))
      {[{date, balance} | points], balance}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp change_pct(change, opening) do
    if Decimal.equal?(opening, 0) do
      nil
    else
      change
      |> Decimal.div(Decimal.abs(opening))
      |> Decimal.mult(100)
      |> Decimal.round(1)
    end
  end

  defp sum_rows(rows, fun) do
    Enum.reduce(rows, Decimal.new(0), fn row, acc -> Decimal.add(acc, fun.(row)) end)
  end

  # Booking date, counterparty and the amount attributed to the category.
  # Split parts carry their own category; the parent is excluded.
  defp category_transactions(%Scope{} = scope, category_id, currency, from, to) do
    from(t in Transaction,
      where:
        t.user_id == ^scope.user.id and t.splitted != 1 and t.booking_date >= ^from and
          t.booking_date <= ^to and t.group_id == ^category_id and
          fragment("coalesce(?, 'EUR')", t.currency) == ^currency,
      order_by: [desc: t.booking_date, desc: t.id],
      select: %{
        id: t.id,
        booking_date: t.booking_date,
        payee: t.payee,
        payer: t.payer,
        purpose: t.purpose,
        amount: t.amount
      }
    )
    |> Repo.all()
  end

  defp totals(rows) do
    {expenses, income} =
      Enum.reduce(rows, {Decimal.new(0), Decimal.new(0)}, fn row, {expenses, income} ->
        if Decimal.negative?(row.amount) do
          {Decimal.add(expenses, Decimal.abs(row.amount)), income}
        else
          {expenses, Decimal.add(income, row.amount)}
        end
      end)

    %{expenses: expenses, income: income, net: Decimal.sub(income, expenses)}
  end

  defp monthly_series(rows, from, to) do
    by_month = Enum.group_by(rows, &Date.beginning_of_month(&1.booking_date))

    from
    |> Date.beginning_of_month()
    |> months_until(Date.beginning_of_month(to))
    |> Enum.map(fn month ->
      totals = totals(Map.get(by_month, month, []))
      %{month: month, expenses: totals.expenses, income: totals.income}
    end)
  end

  defp months_until(first, last) do
    if Date.compare(first, last) == :gt do
      []
    else
      [first | months_until(Date.shift(first, month: 1), last)]
    end
  end

  # Previous period of equal length, ending the day before `from`.
  defp previous_period(%Date{} = from, %Date{} = to) do
    days = Date.diff(to, from)
    prev_to = Date.add(from, -1)
    {Date.add(prev_to, -days), prev_to}
  end
end
