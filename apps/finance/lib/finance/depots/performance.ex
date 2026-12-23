defmodule Finance.Depots.Performance do
  @moduledoc """
  How the depots did over a period compared with a benchmark, all in EUR.

  The stored value snapshots only start when the app began recording, so the
  values here come from the positions held today and daily closes from the
  price source. Quantities are rolled back through the recorded trades, and
  buys and sells inside the period count as cash flows: the return is
  money-weighted (Modified Dietz), so money put in never counts as a gain.

  A holding without a symbol is looked up by ISIN, then by the start of its
  name. A candidate is only used when its latest close is within 5 % of the
  holding's current price, which weeds out other share classes and listings
  with a different price.

  Not included: dividends paid out to the cash account, and positions sold
  completely before today.
  """

  alias Finance.Accounts.Scope
  alias Finance.Depots
  alias Finance.Depots.Fx
  alias Finance.Depots.PriceSource
  alias Finance.Holding
  alias Finance.Trades

  @tolerance Decimal.new("0.05")
  # Fetch a little before `from` so a weekend or holiday start still has a
  # close; a series whose last close is older than this before `to` is stale.
  @lookback_days 10
  @name_words 5

  @doc """
  Compares the depots with `benchmark` (a price source symbol such as `^GSPC`)
  from `from` to `to`.

  The period ends at `as_of`: the latest day up to `to` with a close for every
  priced position and the benchmark, so all of them are compared on the same
  day. Returns `{:ok, report}` or `{:error, reason}` with reason
  `{:benchmark, term}`, `:no_prices` or `:empty_period`.
  """
  def compare(%Scope{} = scope, %Date{} = from, %Date{} = to, benchmark) do
    fetch_from = Date.add(from, -@lookback_days)

    with {:ok, bench} <- benchmark_series(benchmark, fetch_from, from, to) do
      holdings = holdings(scope)
      resolved = resolve_all(holdings, fetch_from, from, to)

      currencies =
        [bench.currency | Enum.flat_map(resolved, fn {_key, found} -> currencies(found) end)]

      fx = fx_histories(currencies, fetch_from, to)

      {priced, missing} = pick_all(holdings, resolved, fx)

      report(scope, priced, missing, bench, fx, from)
    end
  end

  ## Inputs

  defp holdings(scope) do
    for depot <- Depots.list_depots(scope),
        holding <- depot.holdings,
        holding.isin || holding.symbol,
        do: holding
  end

  defp key(%Holding{symbol: symbol}) when is_binary(symbol) and symbol != "", do: symbol
  defp key(%Holding{isin: isin}), do: isin

  defp benchmark_series(symbol, fetch_from, from, to) do
    case PriceSource.impl().history(symbol, fetch_from, to) do
      {:ok, %{closes: closes} = series} ->
        if usable?(closes, from, to),
          do: {:ok, Map.put(series, :symbol, symbol)},
          else: {:error, {:benchmark, :no_history}}

      {:error, reason} ->
        {:error, {:benchmark, reason}}
    end
  end

  defp fx_histories(currencies, fetch_from, to) do
    currencies
    |> Enum.uniq()
    |> Enum.reject(&(&1 == "EUR"))
    |> Task.async_stream(
      fn currency ->
        {currency, PriceSource.impl().history(Fx.symbol(currency), fetch_from, to)}
      end,
      timeout: 15_000,
      on_timeout: :kill_task
    )
    |> Enum.flat_map(fn
      {:ok, {currency, {:ok, %{closes: closes}}}} -> [{currency, closes}]
      _ -> []
    end)
    |> Map.new()
    |> Map.put("EUR", :one)
  end

  ## Finding a price history per holding

  # One lookup per symbol or ISIN, even when several depots hold it.
  defp resolve_all(holdings, fetch_from, from, to) do
    holdings
    |> Enum.uniq_by(&key/1)
    |> Task.async_stream(
      fn holding -> {key(holding), candidates(holding, fetch_from, from, to)} end,
      timeout: 60_000,
      on_timeout: :kill_task
    )
    |> Enum.flat_map(fn
      {:ok, result} -> [result]
      {:exit, _} -> []
    end)
    |> Map.new()
  end

  # Candidate series that reach back to `from`, best match first. A symbol
  # set on the holding is the only candidate. Otherwise the ISIN's listings
  # come first and the name is only searched when none of them has a usable
  # history: a name also matches other share classes of the same fund.
  defp candidates(%Holding{symbol: symbol} = holding, fetch_from, from, to)
       when is_binary(symbol) and symbol != "",
       do: series_for(holding, [symbol], fetch_from, from, to)

  defp candidates(holding, fetch_from, from, to) do
    [holding.isin, name_query(holding.name)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.reduce_while([], fn query, [] ->
      case series_for(holding, search(query), fetch_from, from, to) do
        [] -> {:cont, []}
        found -> {:halt, found}
      end
    end)
  end

  # Stops at the first series quoted in the holding's own currency at a
  # matching price, so the common case costs one history request.
  defp series_for(holding, symbols, fetch_from, from, to) do
    Enum.reduce_while(symbols, [], fn symbol, found ->
      case PriceSource.impl().history(symbol, fetch_from, to) do
        {:ok, %{closes: closes} = series} ->
          if usable?(closes, from, to) do
            series = Map.put(series, :symbol, symbol)

            if series.currency == holding.currency and
                 close_enough?(last_close(closes), holding.current_price),
               do: {:halt, [series]},
               else: {:cont, found ++ [series]}
          else
            {:cont, found}
          end

        {:error, _} ->
          {:cont, found}
      end
    end)
  end

  defp search(query) do
    case PriceSource.impl().search(query) do
      {:ok, symbols} -> symbols
      {:error, _} -> []
    end
  end

  # "Nordea 1-Asia ex Japan Equity Actions Nom. BP-USD o.N." → "Nordea 1 Asia ex Japan"
  defp name_query(nil), do: nil

  defp name_query(name) do
    name
    |> String.replace("-", " ")
    |> String.split()
    |> Enum.take(@name_words)
    |> Enum.join(" ")
  end

  defp currencies(found), do: Enum.map(found, & &1.currency)

  defp pick_all(holdings, resolved, fx) do
    Enum.reduce(holdings, {[], []}, fn holding, {priced, missing} ->
      case pick(holding, Map.get(resolved, key(holding), []), fx) do
        nil -> {priced, missing ++ [holding]}
        series -> {priced ++ [{holding, series}], missing}
      end
    end)
  end

  defp pick(holding, found, fx) do
    target = holding_price_eur(holding)

    Enum.find(found, fn series ->
      cond do
        series.currency == holding.currency ->
          close_enough?(last_close(series.closes), holding.current_price)

        is_nil(target) ->
          false

        true ->
          {date, _close} = List.last(series.closes)
          close_enough?(price_eur(series, fx, date), target)
      end
    end)
  end

  defp holding_price_eur(%Holding{current_price: nil}), do: nil
  defp holding_price_eur(%Holding{currency: "EUR", current_price: price}), do: price
  defp holding_price_eur(%Holding{fx_rate_eur: nil}), do: nil

  defp holding_price_eur(%Holding{current_price: price, fx_rate_eur: rate}),
    do: Decimal.mult(price, rate)

  # Without a current price there is nothing to check against: take the series.
  defp close_enough?(_close, nil), do: true
  defp close_enough?(nil, _price), do: false

  defp close_enough?(close, price) do
    if Decimal.gt?(price, 0) do
      close
      |> Decimal.sub(price)
      |> Decimal.abs()
      |> Decimal.div(price)
      |> Decimal.lte?(@tolerance)
    else
      false
    end
  end

  ## Report

  defp report(_scope, [], _missing, _bench, _fx, _from), do: {:error, :no_prices}

  defp report(scope, priced, missing, bench, fx, from) do
    as_of =
      [bench | Enum.map(priced, &elem(&1, 1))]
      |> Enum.map(fn series -> series.closes |> List.last() |> elem(0) end)
      |> Enum.min(Date)

    if Date.compare(as_of, from) != :gt do
      {:error, :empty_period}
    else
      trades = Enum.group_by(Trades.list_trades(scope), &{&1.depot_id, &1.isin})

      positions =
        Enum.map(priced, fn {holding, series} -> {holding, series, trades_of(trades, holding)} end)

      points = month_ends(from, as_of)

      {:ok,
       %{
         from: from,
         as_of: as_of,
         portfolio: portfolio(positions, fx, from, as_of),
         benchmark: benchmark(bench, fx, from, as_of),
         month_end:
           Enum.map(points, fn date ->
             %{
               date: date,
               portfolio_pct: positions |> dietz(fx, from, date) |> pct(),
               benchmark_pct: bench |> change(fx, from, date) |> pct()
             }
           end),
         positions: Enum.map(positions, &position(&1, fx, from, as_of)),
         missing:
           Enum.map(
             missing,
             &%{name: &1.name, isin: &1.isin, value_eur: Holding.current_value_eur(&1)}
           )
       }}
    end
  end

  defp trades_of(trades, holding), do: Map.get(trades, {holding.depot_id, holding.isin}, [])

  defp portfolio(positions, fx, from, as_of) do
    flows = flows(positions, fx, from, as_of)

    %{
      return_pct: positions |> dietz(fx, from, as_of) |> pct(),
      start_value_eur: value(positions, fx, from),
      end_value_eur: value(positions, fx, as_of),
      net_flows_eur: flows |> Enum.map(&elem(&1, 1)) |> sum()
    }
  end

  defp benchmark(bench, fx, from, as_of) do
    %{
      symbol: bench.symbol,
      currency: bench.currency,
      return_pct: bench |> change(fx, from, as_of) |> pct(),
      return_pct_local:
        change(close_at(bench.closes, as_of), close_at(bench.closes, from)) |> pct()
    }
  end

  defp position({holding, series, trades}, fx, from, as_of) do
    %{
      name: holding.name,
      isin: holding.isin,
      symbol: series.symbol,
      value_eur: mult(quantity_at(holding, trades, as_of), price_eur(series, fx, as_of)),
      return_pct: series |> change(fx, from, as_of) |> pct()
    }
  end

  # Modified Dietz: (end − start − flows) / (start + time-weighted flows).
  defp dietz(positions, fx, from, to) do
    start = value(positions, fx, from)
    finish = value(positions, fx, to)
    flows = flows(positions, fx, from, to)
    days = Date.diff(to, from)

    weighted =
      flows
      |> Enum.map(fn {date, amount} ->
        amount |> Decimal.mult(Date.diff(to, date)) |> Decimal.div(days)
      end)
      |> sum()

    base = Decimal.add(start, weighted)
    gain = finish |> Decimal.sub(start) |> Decimal.sub(flows |> Enum.map(&elem(&1, 1)) |> sum())

    if Decimal.gt?(base, 0), do: Decimal.div(gain, base)
  end

  defp value(positions, fx, date) do
    positions
    |> Enum.map(fn {holding, series, trades} ->
      mult(quantity_at(holding, trades, date), price_eur(series, fx, date))
    end)
    |> sum()
  end

  # Buys put money in, sells take it out, valued at that day's close.
  defp flows(positions, fx, from, to) do
    for {_holding, series, trades} <- positions,
        trade <- trades,
        date = DateTime.to_date(trade.executed_at),
        Date.compare(date, from) == :gt and Date.compare(date, to) != :gt,
        amount = mult(signed(trade), price_eur(series, fx, date)),
        amount,
        do: {date, amount}
  end

  # Today's quantity rolled back through the trades after `date`.
  defp quantity_at(holding, trades, date) do
    trades
    |> Enum.filter(&(Date.compare(DateTime.to_date(&1.executed_at), date) == :gt))
    |> Enum.reduce(holding.quantity, &Decimal.sub(&2, signed(&1)))
  end

  defp signed(%{side: "sell", quantity: quantity}), do: Decimal.negate(quantity)
  defp signed(%{quantity: quantity}), do: quantity

  defp change(series, fx, from, to) when is_map(series),
    do: change(price_eur(series, fx, to), price_eur(series, fx, from))

  defp change(nil, _start), do: nil
  defp change(_finish, nil), do: nil

  defp change(finish, start) do
    if Decimal.gt?(start, 0), do: finish |> Decimal.div(start) |> Decimal.sub(1)
  end

  defp price_eur(series, fx, date) do
    case {close_at(series.closes, date), Map.get(fx, series.currency)} do
      {nil, _} -> nil
      {_close, nil} -> nil
      {close, :one} -> close
      {close, rates} -> mult(close, close_at(rates, date))
    end
  end

  # The last close on or before `date`.
  defp close_at(closes, date) do
    Enum.reduce_while(closes, nil, fn {day, close}, last ->
      if Date.compare(day, date) == :gt, do: {:halt, last}, else: {:cont, close}
    end)
  end

  defp last_close([]), do: nil
  defp last_close(closes), do: closes |> List.last() |> elem(1)

  # Reaches back to `from` and is still quoted near `to`: a series that ended
  # long ago would drag the common end date of the comparison back with it.
  defp usable?([{first, _} | _] = closes, from, to) do
    {last, _} = List.last(closes)

    Date.compare(first, from) != :gt and
      Date.compare(last, Date.add(to, -@lookback_days)) != :lt
  end

  defp usable?([], _from, _to), do: false

  defp month_ends(from, as_of) do
    from
    |> Date.end_of_month()
    |> Stream.iterate(&(&1 |> Date.add(1) |> Date.end_of_month()))
    |> Enum.take_while(&(Date.compare(&1, as_of) == :lt))
    |> Enum.reject(&(Date.compare(&1, from) != :gt))
    |> Kernel.++([as_of])
  end

  defp mult(nil, _b), do: nil
  defp mult(_a, nil), do: nil
  defp mult(a, b), do: Decimal.mult(a, b)

  defp sum(values),
    do: values |> Enum.reject(&is_nil/1) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

  defp pct(nil), do: nil
  defp pct(ratio), do: ratio |> Decimal.mult(100) |> Decimal.round(2)
end
