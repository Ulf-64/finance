defmodule Finance.Dashboard do
  @moduledoc """
  Aggregates the numbers the dashboard shows: cash, depot wealth, recent
  bookings, upcoming liquidity and the few alerts worth surfacing on entry.
  """

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Banking
  alias Finance.Depots
  alias Finance.Liquidity
  alias Finance.Notifications
  alias Finance.Tax
  alias Finance.Transactions

  @recent_limit 8

  def summary(%Scope{} = scope) do
    accounts =
      scope
      |> Accounts.list_accounts()
      |> Enum.reject(& &1.closed)

    depots = Depots.list_depots(scope)
    connections = Banking.list_connections(scope)
    cash_balances = sum_account_balances(accounts)
    depot_total = sum(depots, & &1.total)
    # The push alert looks ahead over the default horizon too; with a shorter
    # window here, the dashboard would stay quiet about a trough the alert
    # already announced.
    liquidity_days = Liquidity.default_horizon_days()
    liquidity = Liquidity.forecast(scope, horizon_days: liquidity_days)
    liquidity_threshold = Notifications.get_settings(scope).liquidity_threshold
    today = Date.utc_today()
    month_start = Date.beginning_of_month(today)

    %{
      accounts: accounts,
      depots: depots,
      # Per-currency totals, shown side by side (SPECIFICATION.md §6.11.1).
      # Depot wealth is already converted into EUR (§6.11.4), so it adds to
      # the EUR bucket only.
      cash_balances: cash_balances,
      depot_total: depot_total,
      depot_balances: [{"EUR", depot_total}],
      wealth_balances: add_amount(cash_balances, "EUR", depot_total),
      recent: Transactions.list_transactions(scope, splits: :counted, limit: @recent_limit),
      budgets: over_budget(scope),
      # Sparer-Pauschbetrag of the current year, overall and per depot.
      allowance: Tax.allowance_status(scope),
      anomalies: Transactions.detect_anomalies(scope),
      booking_anomalies: Transactions.detect_booking_anomalies(scope),
      expiring_consents: Enum.filter(connections, &Banking.consent_expiring?/1),
      # Most recent bank fetch over all connections; nil before the first one.
      last_synced_at: last_synced_at(connections),
      liquidity: liquidity,
      liquidity_days: liquidity_days,
      liquidity_threshold: liquidity_threshold,
      liquidity_tight?: Liquidity.tight?(liquidity, liquidity_threshold),
      # Expected balance on the last day of this month, from the same forecast.
      month_end: Liquidity.balance_on(liquidity, Date.end_of_month(today)),
      # Current calendar month so far, in EUR.
      month_income: Transactions.income_total(scope, month_start, today),
      month_expenses: Transactions.expenses_total(scope, month_start, today),
      unassigned_count: Accounts.count_unassigned_transactions(scope)
    }
  end

  # Cash totals per currency. Each account exposes `balances` as
  # `[{currency, amount}]`; summing them keeps currencies separate instead of
  # inventing an exchange rate.
  defp sum_account_balances(accounts) do
    accounts
    |> Enum.flat_map(& &1.balances)
    |> Enum.reduce(%{}, fn {currency, amount}, acc ->
      Map.update(acc, currency, amount, &Decimal.add(&1, amount))
    end)
    |> Enum.sort_by(fn {currency, _} -> {currency != "EUR", currency} end)
  end

  defp add_amount(balances, currency, amount) do
    balances
    |> Enum.map(fn
      {^currency, existing} -> {currency, Decimal.add(existing, amount)}
      other -> other
    end)
    |> then(fn balances ->
      if Enum.any?(balances, fn {code, _} -> code == currency end),
        do: balances,
        else: balances ++ [{currency, amount}]
    end)
    |> Enum.sort_by(fn {code, _} -> {code != "EUR", code} end)
  end

  defp over_budget(scope) do
    scope
    |> Transactions.budgets_with_current_spend()
    |> Enum.filter(&(&1.progress_pct >= 100 and &1.group.show_in_reports))
  end

  defp last_synced_at(connections) do
    connections
    |> Enum.map(& &1.last_synced_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  defp sum(rows, fun) do
    Enum.reduce(rows, Decimal.new(0), fn row, acc -> Decimal.add(acc, fun.(row)) end)
  end
end
