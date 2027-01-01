defmodule Finance.Tax.GermanyTest do
  use ExUnit.Case, async: true

  alias Finance.Tax.Germany
  alias Finance.Trade

  # A FIFO sale as `Finance.Tax.Fifo` returns it; only the fields the rules read.
  defp sale(asset_class, gain, attrs \\ []) do
    %{
      trade: %Trade{
        asset_class: asset_class,
        isin: Keyword.get(attrs, :isin, "DE0007164600"),
        executed_at: Keyword.get(attrs, :at, ~U[2026-05-01 10:00:00Z])
      },
      gain_eur: gain && Decimal.new(gain),
      status: Keyword.get(attrs, :status, :exact)
    }
  end

  defp assert_dec(actual, expected) do
    assert Decimal.equal?(actual, expected), "expected #{expected}, got #{inspect(actual)}"
  end

  test "nets both pots, applies the Teilfreistellung and the allowance" do
    sales = [
      sale("share", "3000"),
      sale("share", "-500"),
      # Equity fund: 30 % of 1,000 is exempt.
      sale("fund", "1000", isin: "IE00B4L5Y983"),
      sale("other", "-200", isin: "DE0001102580")
    ]

    result = Germany.estimate(2026, sales)

    assert_dec(result.share.net, "2500")
    assert_dec(result.other.exempt, "300")
    assert_dec(result.other.net, "500")
    assert_dec(result.income, "3000")
    assert_dec(result.allowance_used, "1000")
    assert_dec(result.taxable, "2000")
    assert_dec(result.tax.income_tax, "500.00")
    assert_dec(result.tax.soli, "27.50")
    assert_dec(result.tax.church, "0")
    assert_dec(result.tax.total, "527.50")
  end

  test "share losses do not offset other gains and are carried forward" do
    result = Germany.estimate(2026, [sale("share", "-1000"), sale("fund", "1000")])

    assert_dec(result.income, "700")
    assert_dec(result.allowance_used, "700")
    assert_dec(result.allowance_left, "300")
    assert_dec(result.taxable, "0")
    assert_dec(result.carry_forward.share, "1000")
    assert_dec(result.carry_forward.other, "0")
  end

  test "other losses offset share gains" do
    result = Germany.estimate(2026, [sale("share", "2000"), sale("other", "-1500")])

    assert_dec(result.income, "500")
    assert_dec(result.carry_forward.other, "0")
  end

  test "other losses beyond all gains are carried forward in the general pot" do
    result = Germany.estimate(2026, [sale("share", "300"), sale("other", "-1000")])

    assert_dec(result.income, "0")
    assert_dec(result.carry_forward.other, "700")
    assert_dec(result.carry_forward.share, "0")
  end

  test "fund losses are reduced by the Teilfreistellung, mixed funds by 15 %" do
    isin = "LU0000000001"
    sales = [sale("share", "2000"), sale("fund", "-1000", isin: isin)]

    result = Germany.estimate(2026, sales, %{fund_classes: %{isin => "mixed"}})

    assert_dec(result.other.losses, "850")
    assert_dec(result.income, "1150")
  end

  test "joint assessment doubles the allowance" do
    result = Germany.estimate(2026, [sale("share", "1800")], %{joint: true})

    assert_dec(result.allowance, "2000")
    assert_dec(result.taxable, "0")
  end

  test "church tax reduces the flat tax" do
    # Taxable 10,000: 10,000 / 4.09 = 2,444.99; Soli 5.5 % = 134.47; church 9 % = 220.05.
    result =
      Germany.estimate(2026, [sale("share", "11000")], %{church_rate: Decimal.new("0.09")})

    assert_dec(result.tax.income_tax, "2444.99")
    assert_dec(result.tax.soli, "134.47")
    assert_dec(result.tax.church, "220.05")
    assert_dec(result.tax.total, "2799.51")
  end

  test "losses carried in from the previous year reduce their own pot" do
    result =
      Germany.estimate(2026, [sale("share", "1500")], %{
        carry_in: %{share: Decimal.new("400"), other: Decimal.new("0")}
      })

    assert_dec(result.share.net, "1100")
    assert_dec(result.income, "1100")
  end

  test "only sales of the year count; unknown sales are reported, not guessed" do
    sales = [
      sale("share", "500"),
      sale("share", "900", at: ~U[2025-12-31 12:00:00Z]),
      sale("share", nil, status: :unknown),
      sale("share", "100", status: :estimated)
    ]

    result = Germany.estimate(2026, sales)

    assert_dec(result.income, "600")
    assert result.unknown_sales == 1
    assert result.estimated?
  end

  describe "capital incomes" do
    defp income(kind, gross, attrs \\ []) do
      %{
        kind: kind,
        isin: Keyword.get(attrs, :isin),
        received_on: Keyword.get(attrs, :on, ~D[2026-06-01]),
        gross_eur: Decimal.new(gross),
        tax_withheld_eur: attrs |> Keyword.get(:withheld) |> then(&(&1 && Decimal.new(&1)))
      }
    end

    test "interest goes into the general pot and is offset by other losses only" do
      sales = [sale("share", "-800"), sale("other", "-100", isin: "DE0001102580")]
      incomes = [income("interest", "600", withheld: "10"), income("dividend", "200")]

      result = Germany.estimate(2026, sales, %{}, incomes)

      assert_dec(result.other.income, "800")
      # 800 − 100; the share loss stays in its own pot.
      assert_dec(result.other.net, "700")
      assert_dec(result.share.net, "-800")
      assert_dec(result.income, "700")
      assert_dec(result.withheld, "10")
    end

    test "fund distributions get the Teilfreistellung of their class" do
      incomes = [income("distribution", "1000", isin: "IE00B4L5Y983")]

      result =
        Germany.estimate(2026, [], %{fund_classes: %{"IE00B4L5Y983" => "mixed"}}, incomes)

      assert_dec(result.other.exempt, "150")
      assert_dec(result.other.income, "850")
      assert_dec(result.income, "850")
    end

    test "a Vorabpauschale gets the Teilfreistellung like a distribution" do
      incomes = [income("vorabpauschale", "100", isin: "IE00B4L5Y983")]

      result = Germany.estimate(2026, [], %{}, incomes)

      assert_dec(result.other.exempt, "30")
      assert_dec(result.income, "70")
    end

    test "only incomes of the year count" do
      incomes = [income("interest", "50"), income("interest", "70", on: ~D[2025-12-31])]

      result = Germany.estimate(2026, [], %{}, incomes)

      assert_dec(result.income, "50")
      assert_dec(result.withheld, "0")
    end
  end
end
