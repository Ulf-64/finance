defmodule Finance.Tax.VorabpauschaleTest do
  use ExUnit.Case, async: true

  alias Finance.Tax.Fifo
  alias Finance.Tax.Vorabpauschale
  alias Finance.Trade

  @isin "IE00B4L5Y983"
  @key {1, @isin}

  defp d(value), do: Decimal.new(value)

  defp buy(id, quantity, executed_at) do
    %Trade{
      id: id,
      depot_id: 1,
      isin: @isin,
      name: "World ETF",
      asset_class: "fund",
      side: "buy",
      quantity: d(quantity),
      price: d("100"),
      currency: "EUR",
      fees: d("0"),
      fx_rate_eur: d("1"),
      executed_at: executed_at
    }
  end

  defp sell(id, quantity, executed_at) do
    %{buy(id, quantity, executed_at) | side: "sell", price: d("120")}
  end

  # 10 units held since before 2026 (opening lot).
  defp position(since \\ ~D[2025-01-01]),
    do: %{@key => %{quantity: d("10"), name: "World ETF", since: since}}

  defp prices(start, finish), do: %{{@isin, 2025} => d(start), {@isin, 2026} => d(finish)}

  defp compute(trades, positions, prices, incomes \\ []),
    do: Vorabpauschale.compute(trades, positions, prices, incomes, [2026])

  test "Basiszins per year; unknown years are nil" do
    assert Decimal.equal?(Vorabpauschale.base_rate(2026), "0.032")
    assert Decimal.equal?(Vorabpauschale.base_rate(2025), "0.0253")
    assert Vorabpauschale.base_rate(2027) == nil
  end

  test "received on the first working day of the following year" do
    # 2 January 2027 is a Saturday, 2 January 2026 a Friday.
    assert Vorabpauschale.received_on(2027) == ~D[2027-01-04]
    assert Vorabpauschale.received_on(2026) == ~D[2026-01-02]
  end

  test "start price × 70 % × Basiszins for units held the whole year" do
    result = compute([], position(), prices("100", "110"))

    # 100 × 0.7 × 0.032 = 2.24 per unit.
    assert [income] = result.incomes
    assert income.kind == "vorabpauschale"
    assert income.year == 2026
    assert income.received_on == ~D[2027-01-04]
    assert Decimal.equal?(income.gross_eur, "22.40")
    assert income.estimated?
    assert Decimal.equal?(result.per_unit[{1, @isin, :opening}], "2.24")
    assert result.missing == MapSet.new()
  end

  test "capped by the year's gain and zero after a loss" do
    assert [income] = compute([], position(), prices("100", "101")).incomes
    assert Decimal.equal?(income.gross_eur, "10.00")

    assert compute([], position(), prices("100", "95")).incomes == []
  end

  test "distributions of the year reduce it" do
    distribution = %{
      kind: "distribution",
      depot_id: 1,
      isin: @isin,
      received_on: ~D[2026-06-15],
      gross_eur: d("10")
    }

    # 2.24 − 10 / 10 units = 1.24 per unit.
    assert [income] = compute([], position(), prices("100", "110"), [distribution]).incomes
    assert Decimal.equal?(income.gross_eur, "12.40")
  end

  test "units bought during the year count from the month of purchase" do
    trades = [buy(7, "10", ~U[2026-03-10 10:00:00Z])]
    positions = %{@key => %{quantity: d("10"), name: "World ETF", since: ~D[2026-01-01]}}

    result = compute(trades, positions, prices("100", "110"))

    # Two full months before March: 10 × 2.24 × 10/12.
    assert [income] = result.incomes
    assert Decimal.equal?(income.gross_eur, "18.67")
    refute income.estimated?
    assert Decimal.equal?(Decimal.round(result.per_unit[{1, @isin, 7}], 4), "1.8667")
  end

  test "an opening lot with a purchase date in the year is reduced too" do
    assert [income] = compute([], position(~D[2026-07-20]), prices("100", "110")).incomes
    # Six full months before July: 22.40 × 6/12.
    assert Decimal.equal?(income.gross_eur, "11.20")
  end

  test "an opening lot held only from a later year does not count" do
    result = compute([], position(~D[2027-01-01]), prices("100", "110"))

    assert result.incomes == []
    assert result.required == MapSet.new()
  end

  test "units sold before the end of the year do not count" do
    trades = [buy(7, "10", ~U[2026-02-01 10:00:00Z]), sell(8, "10", ~U[2026-11-01 10:00:00Z])]

    assert compute(trades, %{}, prices("100", "110")).incomes == []
  end

  test "reports missing year-end prices and skips the year" do
    result = compute([], position(), %{{@isin, 2026} => d("110")})

    assert result.incomes == []
    assert result.missing == MapSet.new([{@isin, 2025}])
    assert result.required == MapSet.new([{@isin, 2025}, {@isin, 2026}])
  end

  test "years without a positive Basiszins need no prices" do
    result = Vorabpauschale.compute([], position(~D[2020-01-01]), %{}, [], [2022, 2027])

    assert result.required == MapSet.new()
  end

  test "a later sale's gain is reduced by the Vorabpauschalen of the sold units" do
    trades = [buy(7, "10", ~U[2025-05-01 10:00:00Z]), sell(8, "4", ~U[2027-02-01 10:00:00Z])]
    %{per_unit: per_unit} = compute(trades, %{}, prices("100", "110"))
    %{sales: sales} = Fifo.match(trades)

    assert [sale] = Vorabpauschale.apply_to_sales(sales, per_unit)
    # Gain 4 × 20 = 80, minus 4 × 2.24.
    assert Decimal.equal?(sale.vorabpauschale_eur, "8.96")
    assert Decimal.equal?(sale.gain_eur, "71.04")
  end
end
