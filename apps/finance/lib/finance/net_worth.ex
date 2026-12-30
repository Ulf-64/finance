defmodule Finance.NetWorth do
  @moduledoc """
  Net worth over time: account balances plus depot values, in EUR, one point
  per month end and one for today.

  Account balances come from `Finance.Reports.account_balances/4`, so they
  rest on the same bank anchors and support points as the reports. Closed
  accounts are left out, like in the dashboard's "Gesamtvermögen", so the last
  point matches it. Accounts in other currencies are converted at today's
  rate (`Finance.Depots.Fx`); there are no historical rates. A currency
  without a rate is left out and listed under `:missing_currencies`.

  Depot values come from the daily `DepotValueSnapshot`s, carrying the last
  snapshot forward. Before a depot's first snapshot its value is unknown and
  counts as zero; `:depots_since` says from when depot values exist.
  """

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Depot
  alias Finance.Depots.Fx
  alias Finance.DepotValueSnapshot
  alias Finance.Repo
  alias Finance.Reports
  alias Finance.Transaction

  @type point :: %{
          date: Date.t(),
          accounts: Decimal.t(),
          depots: Decimal.t(),
          total: Decimal.t()
        }

  @doc """
  Month-end series from the month of the first booking (or first depot
  snapshot) up to `:today`.

  Options: `:today` (default `Date.utc_today/0`) and `:rate` – a function
  `currency -> {:ok, rate} | {:error, reason}` (default `Fx.rate_to_eur/1`).
  """
  @spec history(Scope.t(), keyword()) :: %{
          points: [point()],
          depots_since: Date.t() | nil,
          converted_currencies: [String.t()],
          missing_currencies: [String.t()]
        }
  def history(%Scope{} = scope, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    rate_fun = Keyword.get(opts, :rate, &Fx.rate_to_eur/1)
    snapshots = depot_snapshots(scope, today)
    depots_since = snapshots |> Enum.map(& &1.date) |> Enum.min(Date, fn -> nil end)

    case start_date(scope, depots_since) do
      nil ->
        %{points: [], depots_since: nil, converted_currencies: [], missing_currencies: []}

      start ->
        dates = month_ends(start, today)
        rows = open_account_rows(scope, start, today)
        {rates, missing} = rates(rows, rate_fun)

        points =
          Enum.map(dates, fn date ->
            accounts = accounts_at(rows, rates, date)
            depots = depots_at(snapshots, date)

            %{
              date: date,
              accounts: accounts,
              depots: depots,
              total: Decimal.add(accounts, depots)
            }
          end)

        %{
          points: points,
          depots_since: depots_since,
          converted_currencies: rates |> Map.keys() |> Enum.reject(&(&1 == "EUR")) |> Enum.sort(),
          missing_currencies: missing
        }
    end
  end

  defp start_date(scope, depots_since) do
    first_booking =
      Repo.one(
        from t in Transaction, where: t.user_id == ^scope.user.id, select: min(t.booking_date)
      )

    [first_booking, depots_since]
    |> Enum.reject(&is_nil/1)
    |> Enum.min(Date, fn -> nil end)
  end

  # The last day of every month from `start`'s month on, then `today`.
  defp month_ends(start, today) do
    start
    |> Date.end_of_month()
    |> Stream.iterate(&(&1 |> Date.add(1) |> Date.end_of_month()))
    |> Enum.take_while(&(Date.compare(&1, today) == :lt))
    |> Kernel.++([today])
  end

  defp open_account_rows(scope, from, to) do
    scope
    |> Reports.account_balances(from, to)
    |> Map.fetch!(:rows)
    |> Enum.reject(& &1.account.closed)
    |> Enum.map(fn row ->
      %{currency: row.account.currency || "EUR", points: Map.new(row.points)}
    end)
  end

  # One rate per currency. A currency whose rate can't be fetched drops out.
  defp rates(rows, rate_fun) do
    rows
    |> Enum.map(& &1.currency)
    |> Enum.uniq()
    |> Enum.reduce({%{}, []}, fn
      "EUR", {rates, missing} ->
        {Map.put(rates, "EUR", Decimal.new(1)), missing}

      currency, {rates, missing} ->
        case rate_fun.(currency) do
          {:ok, rate} -> {Map.put(rates, currency, rate), missing}
          {:error, _reason} -> {rates, missing ++ [currency]}
        end
    end)
  end

  defp accounts_at(rows, rates, date) do
    Enum.reduce(rows, Decimal.new(0), fn row, acc ->
      with %Decimal{} = rate <- Map.get(rates, row.currency),
           %Decimal{} = balance <- Map.get(row.points, date) do
        balance |> Decimal.mult(rate) |> Decimal.round(2) |> Decimal.add(acc)
      else
        _ -> acc
      end
    end)
  end

  defp depot_snapshots(scope, today) do
    Repo.all(
      from s in DepotValueSnapshot,
        join: d in Depot,
        on: d.id == s.depot_id,
        where: d.user_id == ^scope.user.id and s.date <= ^today,
        order_by: [asc: s.date],
        select: %{depot_id: s.depot_id, date: s.date, value: s.value_eur}
    )
  end

  # Sum over depots of the latest snapshot on or before `date`.
  defp depots_at(snapshots, date) do
    snapshots
    |> Enum.filter(&(Date.compare(&1.date, date) != :gt))
    |> Enum.group_by(& &1.depot_id)
    |> Enum.reduce(Decimal.new(0), fn {_depot_id, depot_snapshots}, acc ->
      depot_snapshots |> List.last() |> Map.fetch!(:value) |> Decimal.add(acc)
    end)
  end
end
