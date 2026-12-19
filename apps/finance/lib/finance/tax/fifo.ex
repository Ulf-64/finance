defmodule Finance.Tax.Fifo do
  @moduledoc """
  Matches sells against buy lots, first in first out, per depot and ISIN.

  Pure: takes `Finance.Trade` structs, touches no database. All amounts are
  `Decimal` and kept at full precision; rounding is up to the caller.

    * Cost of a lot in EUR = (quantity × price + fees) × FX rate of the buy
    * Proceeds in EUR = (quantity × price − fees) × FX rate of the sell
    * Fees are in the trade's currency; a lot's fees are split over its
      quantity when only part of it is sold

  ## Missing history

  The broker history may not reach back to the first buy. The units bought
  before the history are

      current quantity − (known buys − known sells)

  with the current quantity from `opts[:positions]` (0 when absent, e.g. a
  position that was sold completely). They become an `:opening` lot at the
  *front* of the queue, because under FIFO they are the oldest units and are
  sold first. Its EUR price per unit comes from `opts[:positions]` too (e.g.
  the holding's purchase price); a sale that uses it is `:estimated`. Without
  a price the cost is unknown and the sale is `:unknown`, never a gain on
  zero cost.

  ## Result

      %{
        sales: [%{trade: sell, lots: [lot], proceeds_eur, cost_eur, gain_eur, status}],
        open_lots: [lot]
      }

  A lot is `%{trade: Trade.t() | :opening, quantity: Decimal.t(), cost_eur: Decimal.t() | nil}`.
  `status` is `:exact`, `:estimated` (opening lot used) or `:unknown` (a cost
  or the proceeds could not be stated in EUR, e.g. missing FX rate).
  """

  alias Finance.Trade

  @doc """
  Runs the FIFO matching over `trades` (any order, any depots and ISINs).

  Options:

    * `:positions` – `%{{depot_id, isin} => %{quantity: Decimal.t(), price_eur: Decimal.t() | nil}}`,
      the current position and the EUR price per unit for units bought before
      the history
  """
  def match(trades, opts \\ []) when is_list(trades) do
    positions = Keyword.get(opts, :positions, %{})

    {sales, open_lots} =
      trades
      |> Enum.group_by(&{&1.depot_id, &1.isin})
      |> Enum.map(fn {key, group} -> match_group(group, Map.get(positions, key)) end)
      |> Enum.reduce({[], []}, fn {sales, lots}, {all_sales, all_lots} ->
        {all_sales ++ sales, all_lots ++ lots}
      end)

    %{
      sales: Enum.sort(sales, &chronological?(&1.trade, &2.trade)),
      open_lots: Enum.sort(open_lots, &chronological?(&1.trade, &2.trade))
    }
  end

  defp match_group(trades, position) do
    {quantity, price} =
      case position do
        %{quantity: quantity} = position -> {quantity, Map.get(position, :price_eur)}
        nil -> {Decimal.new(0), nil}
      end

    unknown = Decimal.sub(quantity, net_quantity(trades))
    opening = if Decimal.gt?(unknown, 0), do: opening_lot(unknown, price), else: []

    {lots, sales} =
      trades
      |> Enum.sort(&chronological?/2)
      |> Enum.reduce({opening, []}, fn
        %Trade{side: "buy"} = buy, {lots, sales} ->
          {lots ++ [new_lot(buy)], sales}

        %Trade{side: "sell"} = sell, {lots, sales} ->
          {used, rest, shortfall} = take(lots, sell.quantity, [])
          # Only reached when the history is inconsistent (a sell before its
          # buy); the uncovered units are priced like the opening lot.
          used =
            if Decimal.gt?(shortfall, 0), do: used ++ opening_lot(shortfall, price), else: used

          {rest, [sale(sell, used) | sales]}
      end)

    {Enum.reverse(sales), lots}
  end

  defp new_lot(%Trade{} = buy) do
    gross = buy.quantity |> Decimal.mult(buy.price) |> Decimal.add(buy.fees)
    %{trade: buy, quantity: buy.quantity, cost_eur: to_eur(gross, buy)}
  end

  # Takes `quantity` units from the front of `lots`. Returns the used lots,
  # the remaining lots and the quantity no lot could cover.
  defp take(lots, quantity, used) do
    cond do
      Decimal.eq?(quantity, 0) ->
        {Enum.reverse(used), lots, quantity}

      lots == [] ->
        {Enum.reverse(used), [], quantity}

      true ->
        [lot | rest] = lots

        if Decimal.compare(lot.quantity, quantity) != :gt do
          take(rest, Decimal.sub(quantity, lot.quantity), [lot | used])
        else
          part = %{
            lot
            | quantity: quantity,
              cost_eur: share(lot.cost_eur, quantity, lot.quantity)
          }

          remaining = %{
            lot
            | quantity: Decimal.sub(lot.quantity, quantity),
              cost_eur: sub(lot.cost_eur, part.cost_eur)
          }

          {Enum.reverse([part | used]), [remaining | rest], Decimal.new(0)}
        end
    end
  end

  defp net_quantity(trades) do
    Enum.reduce(trades, Decimal.new(0), fn
      %Trade{side: "buy", quantity: q}, acc -> Decimal.add(acc, q)
      %Trade{side: "sell", quantity: q}, acc -> Decimal.sub(acc, q)
    end)
  end

  defp opening_lot(quantity, price_eur) do
    cost = if price_eur, do: Decimal.mult(quantity, price_eur)
    [%{trade: :opening, quantity: quantity, cost_eur: cost}]
  end

  defp sale(%Trade{} = sell, lots) do
    net = sell.quantity |> Decimal.mult(sell.price) |> Decimal.sub(sell.fees)
    proceeds = to_eur(net, sell)
    cost = lots |> Enum.map(& &1.cost_eur) |> sum()
    gain = sub(proceeds, cost)

    status =
      cond do
        is_nil(gain) -> :unknown
        Enum.any?(lots, &(&1.trade == :opening)) -> :estimated
        true -> :exact
      end

    %{
      trade: sell,
      lots: lots,
      proceeds_eur: proceeds,
      cost_eur: cost,
      gain_eur: gain,
      status: status
    }
  end

  defp to_eur(amount, %Trade{currency: "EUR"}), do: amount
  defp to_eur(_amount, %Trade{fx_rate_eur: nil}), do: nil
  defp to_eur(amount, %Trade{fx_rate_eur: rate}), do: Decimal.mult(amount, rate)

  defp share(nil, _part, _whole), do: nil
  defp share(cost, part, whole), do: cost |> Decimal.mult(part) |> Decimal.div(whole)

  defp sub(nil, _), do: nil
  defp sub(_, nil), do: nil
  defp sub(a, b), do: Decimal.sub(a, b)

  defp sum(amounts) do
    if Enum.any?(amounts, &is_nil/1),
      do: nil,
      else: Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
  end

  # Opening lots have no trade; they sort first (they predate the history).
  defp chronological?(:opening, _), do: true
  defp chronological?(_, :opening), do: false

  defp chronological?(%Trade{} = a, %Trade{} = b) do
    case DateTime.compare(a.executed_at, b.executed_at) do
      :lt -> true
      :gt -> false
      :eq -> (a.id || 0) <= (b.id || 0)
    end
  end
end
