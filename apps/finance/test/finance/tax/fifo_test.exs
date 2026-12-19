defmodule Finance.Tax.FifoTest do
  use ExUnit.Case, async: true

  alias Finance.Tax.Fifo
  alias Finance.Trade

  @isin "DE0007164600"

  defp trade(side, quantity, price, attrs \\ []) do
    struct!(
      Trade,
      Keyword.merge(
        [
          depot_id: 1,
          isin: @isin,
          side: side,
          quantity: Decimal.new(quantity),
          price: Decimal.new(price),
          currency: "EUR",
          fees: Decimal.new("0"),
          fx_rate_eur: nil,
          executed_at: ~U[2026-01-01 10:00:00Z]
        ],
        attrs
      )
    )
  end

  defp day(n), do: DateTime.add(~U[2026-01-01 10:00:00Z], n, :day)
  defp dec(value), do: Decimal.new(value)

  defp assert_dec(actual, expected) do
    assert Decimal.equal?(actual, expected),
           "expected #{expected}, got #{inspect(actual)}"
  end

  test "a partial sell consumes the oldest lot first and splits the next one" do
    trades = [
      trade("buy", "10", "100", fees: dec("1"), executed_at: day(0)),
      trade("buy", "10", "110", fees: dec("2"), executed_at: day(1)),
      trade("sell", "15", "120", fees: dec("3"), executed_at: day(2))
    ]

    %{sales: [sale], open_lots: [open]} = Fifo.match(trades)

    # 10 × 100 + 1 = 1001 from the first lot, half of 10 × 110 + 2 = 551 from the second.
    assert [first, second] = sale.lots
    assert_dec(first.quantity, "10")
    assert_dec(first.cost_eur, "1001")
    assert_dec(second.quantity, "5")
    assert_dec(second.cost_eur, "551")

    assert_dec(sale.cost_eur, "1552")
    # 15 × 120 − 3
    assert_dec(sale.proceeds_eur, "1797")
    assert_dec(sale.gain_eur, "245")
    assert sale.status == :exact

    # The rest of the second lot keeps the other half of its cost.
    assert_dec(open.quantity, "5")
    assert_dec(open.cost_eur, "551")
  end

  test "consecutive sells continue where the previous one stopped and can lose money" do
    trades = [
      trade("buy", "10", "100", executed_at: day(0)),
      trade("sell", "4", "90", executed_at: day(1)),
      trade("sell", "6", "80", executed_at: day(2))
    ]

    %{sales: [first, second], open_lots: []} = Fifo.match(trades)

    assert_dec(first.gain_eur, "-40")
    assert_dec(second.gain_eur, "-120")
  end

  test "input order does not matter: trades are matched by execution time" do
    buy_early = trade("buy", "1", "100", executed_at: day(0))
    buy_late = trade("buy", "1", "200", executed_at: day(1))
    sell = trade("sell", "1", "150", executed_at: day(2))

    %{sales: [sale]} = Fifo.match([sell, buy_late, buy_early])

    assert_dec(sale.gain_eur, "50")
  end

  test "foreign currency uses the FX rate of each trade's own date" do
    trades = [
      trade("buy", "10", "100", currency: "USD", fx_rate_eur: dec("0.9"), executed_at: day(0)),
      trade("sell", "10", "120",
        currency: "USD",
        fees: dec("2"),
        fx_rate_eur: dec("0.8"),
        executed_at: day(1)
      )
    ]

    %{sales: [sale]} = Fifo.match(trades)

    assert_dec(sale.cost_eur, "900")
    # (1200 − 2) × 0.8
    assert_dec(sale.proceeds_eur, "958.4")
    assert_dec(sale.gain_eur, "58.4")
    assert sale.status == :exact
  end

  test "a missing FX rate makes the sale unknown instead of guessing" do
    trades = [
      trade("buy", "10", "100", currency: "USD", fx_rate_eur: dec("0.9"), executed_at: day(0)),
      trade("sell", "10", "120", currency: "USD", executed_at: day(1))
    ]

    %{sales: [sale]} = Fifo.match(trades)

    assert sale.proceeds_eur == nil
    assert sale.gain_eur == nil
    assert sale.status == :unknown
  end

  test "units bought before the history are an opening lot sold first" do
    # The depot holds 7 units now; the history only knows +5 −8 = −3,
    # so 10 units were bought before the history started.
    trades = [
      trade("buy", "5", "100", executed_at: day(0)),
      trade("sell", "8", "120", executed_at: day(1))
    ]

    positions = %{{1, @isin} => %{quantity: dec("7"), price_eur: dec("90")}}
    %{sales: [sale], open_lots: open_lots} = Fifo.match(trades, positions: positions)

    assert [%{trade: :opening} = opening] = sale.lots
    assert_dec(opening.quantity, "8")
    assert_dec(opening.cost_eur, "720")
    assert_dec(sale.gain_eur, "240")
    assert sale.status == :estimated

    assert [%{trade: :opening} = rest, %{trade: %Trade{}} = known] = open_lots
    assert_dec(rest.quantity, "2")
    assert_dec(known.quantity, "5")
  end

  test "a position sold completely without its buys gets its opening lot from quantity 0" do
    trades = [trade("sell", "3", "120")]

    positions = %{{1, @isin} => %{quantity: dec("0"), price_eur: dec("100")}}
    %{sales: [sale], open_lots: []} = Fifo.match(trades, positions: positions)

    assert_dec(sale.gain_eur, "60")
    assert sale.status == :estimated
  end

  test "without an opening price the cost is unknown, never zero" do
    %{sales: [sale]} = Fifo.match([trade("sell", "3", "120")])

    assert [%{trade: :opening, cost_eur: nil}] = sale.lots
    assert sale.cost_eur == nil
    assert sale.gain_eur == nil
    assert sale.status == :unknown
  end

  test "lots never cross depots or securities" do
    trades = [
      trade("buy", "1", "100", executed_at: day(0)),
      trade("buy", "1", "50", depot_id: 2, executed_at: day(0)),
      trade("buy", "1", "10", isin: "IE00B4L5Y983", executed_at: day(0)),
      trade("sell", "1", "150", depot_id: 1, executed_at: day(1))
    ]

    %{sales: [sale], open_lots: open_lots} = Fifo.match(trades)

    assert_dec(sale.gain_eur, "50")
    assert length(open_lots) == 2
  end
end
