defmodule Finance.Tax.Vorabpauschale do
  @moduledoc """
  Vorabpauschale of accumulating and low-distributing funds (§ 18 InvStG).
  Pure: takes trades, positions, prices and incomes, touches no database.
  Estimate, not tax advice.

  Rules (checked 2027-01-01):

    * Basisertrag per unit = price at the start of the year × 70 % of the
      Basiszins of that year. The price at the start of a year is the one at
      the end of the year before.
    * Vorabpauschale per unit = Basisertrag − distributions of the year, not
      below 0 and at most the year's gain per unit (end − start + distributions).
    * Units bought during the year: reduced by 1/12 for every full month
      before the month of purchase.
    * Deemed received on the first working day of the following year, so it
      counts in that year's estimate. It gets the fund's Teilfreistellung like
      a distribution (`Finance.Tax.Germany`).
    * When a unit is sold later, its Vorabpauschalen reduce the gain
      (§ 19 Abs. 1 InvStG), see `apply_to_sales/2`.

  Distributions per unit are the year's distributions of the depot's position
  divided by the units held at the end of the year.

  Sources:

    * https://www.gesetze-im-internet.de/invstg_2018/__18.html
    * https://www.gesetze-im-internet.de/invstg_2018/__19.html
    * BMF letter of 13 January 2026 (Basiszins 2026: 3.20 %)
  """

  alias Finance.Tax.Fifo
  alias Finance.Trade

  @checked ~D[2027-01-01]
  # Basiszins in percent, published by the BMF each January (§ 18 Abs. 4 InvStG).
  @base_rates %{
    2018 => "0.87",
    2019 => "0.52",
    2020 => "0.07",
    2021 => "-0.45",
    2022 => "-0.05",
    2023 => "2.55",
    2024 => "2.29",
    2025 => "2.53",
    2026 => "3.20"
  }
  @share_of_base_rate Decimal.new("0.7")

  def checked, do: @checked

  @doc "Basiszins of `year` as a fraction (e.g. 0.032), or `nil` when not published yet."
  def base_rate(year) do
    case Map.fetch(@base_rates, year) do
      {:ok, percent} -> Decimal.div(Decimal.new(percent), 100)
      :error -> nil
    end
  end

  @doc "First working day of `year` (1 January is a holiday), the day the Vorabpauschale of the year before is received."
  def received_on(year) do
    date = Date.new!(year, 1, 2)

    case Date.day_of_week(date) do
      6 -> Date.add(date, 2)
      7 -> Date.add(date, 1)
      _ -> date
    end
  end

  @doc """
  Computes the Vorabpauschalen of the years `years` (those without a Basiszins
  are skipped).

    * `trades` – `Finance.Trade` structs; only funds (`asset_class: "fund"`) count
    * `positions` – `%{{depot_id, isin} => %{quantity:, since:, name:}}`, the
      current fund positions. Units not covered by the trade history are an
      opening lot held since `since` (a `Date`, `nil` means never counted)
    * `prices` – `%{{isin, year} => price_eur}` at the end of each year
    * `incomes` – capital incomes like `Finance.CapitalIncome`; distributions
      with ISIN and depot reduce the Vorabpauschale

  Returns

      %{
        incomes: [%{id:, kind: "vorabpauschale", year:, depot_id:, isin:, name:,
                    received_on:, gross_eur:, tax_withheld_eur: nil, estimated?:}],
        per_unit: %{{depot_id, isin, trade_id | :opening} => Decimal.t()},
        required: MapSet of {isin, year},
        missing: MapSet of {isin, year}
      }

  `per_unit` sums the Vorabpauschalen per unit of each lot for
  `apply_to_sales/2`. `required` are the year-end prices the computation
  needs, `missing` those of them not in `prices`. `estimated?` is true when
  the opening lot counts: its purchase date is unknown, so it counts for the
  whole year.
  """
  def compute(trades, positions, prices, incomes, years) do
    fund_trades = Enum.filter(trades, &(&1.asset_class == "fund"))
    trades_by_key = Enum.group_by(fund_trades, &{&1.depot_id, &1.isin})
    keys = Enum.uniq(Map.keys(trades_by_key) ++ Map.keys(positions))
    distributions = distributions(incomes)

    initial = %{incomes: [], per_unit: %{}, required: MapSet.new(), missing: MapSet.new()}

    result =
      for key <- keys,
          {year, rate} <- Enum.map(years, &{&1, base_rate(&1)}),
          rate && Decimal.gt?(rate, 0),
          reduce: initial do
        acc ->
          group = Map.get(trades_by_key, key, [])
          position = Map.get(positions, key)
          year_result(acc, key, year, rate, group, position, prices, distributions)
      end

    %{result | incomes: Enum.sort_by(result.incomes, &{&1.received_on, &1.isin})}
  end

  defp year_result(acc, {depot_id, isin} = key, year, rate, group, position, prices, dists) do
    lots = lots_at_end(key, year, group, position)
    quantity = lots |> Enum.map(& &1.quantity) |> sum()
    start = Map.get(prices, {isin, year - 1})
    finish = Map.get(prices, {isin, year})
    missing = for {y, nil} <- [{year - 1, start}, {year, finish}], do: {isin, y}
    required = MapSet.union(acc.required, MapSet.new([{isin, year - 1}, {isin, year}]))

    cond do
      not Decimal.gt?(quantity, 0) ->
        acc

      missing != [] ->
        %{acc | required: required, missing: MapSet.union(acc.missing, MapSet.new(missing))}

      true ->
        distribution = Map.get(dists, {depot_id, isin, year}, Decimal.new(0))
        per_unit = per_unit(start, finish, Decimal.div(distribution, quantity), rate)
        add_lots(%{acc | required: required}, key, year, lots, per_unit, name(group, position))
    end
  end

  # Vorabpauschale per unit held the whole year.
  defp per_unit(start, finish, distribution, rate) do
    base = start |> Decimal.mult(@share_of_base_rate) |> Decimal.mult(rate)
    gain = finish |> Decimal.sub(start) |> Decimal.add(distribution)

    base
    |> Decimal.sub(distribution)
    |> Decimal.min(gain)
    |> Decimal.max(0)
  end

  defp add_lots(acc, {depot_id, isin}, year, lots, per_unit, name) do
    {total, per_unit_map} =
      Enum.reduce(lots, {Decimal.new(0), acc.per_unit}, fn lot, {total, map} ->
        value = Decimal.mult(per_unit, months_factor(lot, year))
        lot_key = {depot_id, isin, lot_id(lot)}

        {Decimal.add(total, Decimal.mult(value, lot.quantity)),
         Map.update(map, lot_key, value, &Decimal.add(&1, value))}
      end)

    gross = Decimal.round(total, 2)

    incomes =
      if Decimal.gt?(gross, 0) do
        [
          %{
            id: "vp-#{depot_id}-#{isin}-#{year}",
            kind: "vorabpauschale",
            year: year,
            depot_id: depot_id,
            isin: isin,
            name: name,
            received_on: received_on(year + 1),
            gross_eur: gross,
            tax_withheld_eur: nil,
            estimated?: Enum.any?(lots, &(&1.trade == :opening))
          }
          | acc.incomes
        ]
      else
        acc.incomes
      end

    %{acc | incomes: incomes, per_unit: per_unit_map}
  end

  # Units bought in `year` count from their month of purchase on.
  defp months_factor(%{trade: %Trade{executed_at: %{year: year, month: month}}}, year),
    do: Decimal.div(13 - month, 12)

  defp months_factor(%{trade: :opening, since: %Date{year: year, month: month}}, year),
    do: Decimal.div(13 - month, 12)

  defp months_factor(_lot, _year), do: Decimal.new(1)

  defp lot_id(%{trade: :opening}), do: :opening
  defp lot_id(%{trade: %Trade{id: id}}), do: id

  # The lots open at the end of `year`: the FIFO matching over the trades up
  # to then, plus the opening lot once it is held.
  defp lots_at_end(key, year, group, position) do
    year_end = DateTime.new!(Date.new!(year, 12, 31), ~T[23:59:59], "Etc/UTC")
    {until, _later} = Enum.split_with(group, &(DateTime.compare(&1.executed_at, year_end) != :gt))
    opening = if held?(position, year), do: opening_quantity(group, position), else: 0
    quantity = Decimal.add(opening, net_quantity(until))

    lots =
      if until == [] do
        [%{trade: :opening, quantity: quantity}]
      else
        Fifo.match(until, positions: %{key => %{quantity: quantity}}).open_lots
      end

    lots
    |> Enum.filter(&Decimal.gt?(&1.quantity, 0))
    |> Enum.map(fn
      %{trade: :opening} = lot -> Map.put(lot, :since, position && position.since)
      lot -> lot
    end)
  end

  defp held?(%{since: %Date{} = since}, year), do: since.year <= year
  defp held?(_position, _year), do: false

  defp opening_quantity(group, %{quantity: quantity}),
    do: Decimal.max(Decimal.sub(quantity, net_quantity(group)), 0)

  defp net_quantity(trades) do
    Enum.reduce(trades, Decimal.new(0), fn
      %Trade{side: "buy", quantity: q}, acc -> Decimal.add(acc, q)
      %Trade{side: "sell", quantity: q}, acc -> Decimal.sub(acc, q)
    end)
  end

  defp distributions(incomes) do
    incomes
    |> Enum.filter(&(&1.kind == "distribution" and &1.isin != nil and &1.depot_id != nil))
    |> Enum.group_by(&{&1.depot_id, &1.isin, &1.received_on.year}, & &1.gross_eur)
    |> Map.new(fn {key, amounts} -> {key, sum(amounts)} end)
  end

  defp name(_group, %{name: name}) when is_binary(name), do: name
  defp name([%Trade{name: name} | _], _position), do: name
  defp name(_group, _position), do: nil

  @doc """
  Reduces the gain of each fund sale by the Vorabpauschalen of the units it
  sold and puts that amount into `:vorabpauschale_eur` (0 for other sales).
  """
  def apply_to_sales(sales, per_unit) do
    Enum.map(sales, fn %{trade: trade} = sale ->
      amount =
        sale.lots
        |> Enum.map(fn lot ->
          value = Map.get(per_unit, {trade.depot_id, trade.isin, lot_id(lot)}, Decimal.new(0))
          Decimal.mult(value, lot.quantity)
        end)
        |> sum()
        |> Decimal.round(2)

      gain = if sale.gain_eur, do: Decimal.sub(sale.gain_eur, amount)
      Map.merge(sale, %{gain_eur: gain, vorabpauschale_eur: amount})
    end)
  end

  defp sum(values), do: Enum.reduce(values, Decimal.new(0), &Decimal.add/2)
end
