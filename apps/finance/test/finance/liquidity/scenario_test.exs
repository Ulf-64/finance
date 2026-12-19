defmodule Finance.Liquidity.ScenarioTest do
  use ExUnit.Case, async: true

  alias Finance.Liquidity.Forecast
  alias Finance.Liquidity.Scenario

  @start ~D[2026-07-10]
  @opening Decimal.new("2000")

  defp rent do
    %{
      label: "Miete",
      amount: Decimal.new("-900"),
      cadence: :monthly,
      next_due: ~D[2026-07-15],
      source: :subscription,
      until: nil
    }
  end

  defp adjustments(attrs) do
    Map.merge(
      %{one_off_amount: nil, one_off_date: nil, monthly_amount: nil},
      attrs
    )
  end

  describe "compare/5" do
    test "without adjustments the scenario equals the baseline" do
      result =
        Scenario.compare([rent()], @opening, @start, 90, adjustments(%{}))

      assert Decimal.equal?(
               result.scenario.closing_balance,
               result.baseline.closing_balance
             )

      assert Decimal.equal?(result.closing_delta, Decimal.new(0))
      assert Decimal.equal?(result.low_point_delta, Decimal.new(0))
    end

    test "a one-off expense lowers the closing balance and the trough" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          90,
          adjustments(%{one_off_amount: Decimal.new("-1500"), one_off_date: ~D[2026-08-01]})
        )

      assert Decimal.equal?(result.baseline.closing_balance, @opening)
      assert Decimal.equal?(result.scenario.closing_balance, Decimal.new("500"))
      assert Decimal.equal?(result.closing_delta, Decimal.new("-1500"))
      assert Decimal.equal?(result.low_point_delta, Decimal.new("-1500"))
    end

    test "a positive one-off raises the balance" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          90,
          adjustments(%{one_off_amount: Decimal.new("1000"), one_off_date: @start})
        )

      assert Decimal.equal?(result.closing_delta, Decimal.new("1000"))
    end

    test "a monthly change applies once per month in the window" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          90,
          adjustments(%{monthly_amount: Decimal.new("500")})
        )

      # 10.07., 10.08. and 10.09. — the October one is past the horizon.
      assert Decimal.equal?(result.closing_delta, Decimal.new("1500"))
    end

    test "a one-off outside the horizon does not change anything" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          30,
          adjustments(%{one_off_amount: Decimal.new("-500"), one_off_date: ~D[2026-09-01]})
        )

      assert Decimal.equal?(result.closing_delta, Decimal.new(0))
      assert result.one_off_ignored?
    end

    test "a one-off before the start date is reported as ignored" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          90,
          adjustments(%{one_off_amount: Decimal.new("-500"), one_off_date: ~D[2026-07-01]})
        )

      assert Decimal.equal?(result.closing_delta, Decimal.new(0))
      assert result.one_off_ignored?
    end

    test "a one-off inside the window is not reported as ignored" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          90,
          adjustments(%{one_off_amount: Decimal.new("-500"), one_off_date: ~D[2026-08-01]})
        )

      refute result.one_off_ignored?
    end

    test "without a one-off nothing is reported as ignored" do
      result =
        Scenario.compare(
          [],
          @opening,
          @start,
          30,
          adjustments(%{monthly_amount: Decimal.new("50")})
        )

      refute result.one_off_ignored?
    end

    test "the scenario still projects the regular items" do
      result = Scenario.compare([rent()], @opening, @start, 30, adjustments(%{}))

      assert Decimal.equal?(
               result.baseline.closing_balance,
               Forecast.project([rent()], @opening, @start, 30).closing_balance
             )
    end
  end

  describe "active?/1" do
    test "false without any non-zero adjustment" do
      refute Scenario.active?(adjustments(%{}))
      refute Scenario.active?(adjustments(%{one_off_amount: Decimal.new(0)}))
    end

    test "true as soon as one amount is set" do
      assert Scenario.active?(adjustments(%{one_off_amount: Decimal.new("-1")}))
      assert Scenario.active?(adjustments(%{monthly_amount: Decimal.new("1")}))
    end
  end

  describe "parse/1" do
    test "reads blank fields as no change" do
      assert Scenario.parse(%{
               "one_off_amount" => "",
               "one_off_date" => "",
               "monthly_amount" => ""
             }) == adjustments(%{})
    end

    test "accepts German decimal commas and signs" do
      parsed =
        Scenario.parse(%{
          "one_off_amount" => "-5.000,50",
          "one_off_date" => "2026-08-01",
          "monthly_amount" => "+200"
        })

      assert Decimal.equal?(parsed.one_off_amount, Decimal.new("-5000.50"))
      assert parsed.one_off_date == ~D[2026-08-01]
      assert Decimal.equal?(parsed.monthly_amount, Decimal.new("200"))
    end

    test "ignores unparsable input instead of raising" do
      assert Scenario.parse(%{
               "one_off_amount" => "viel",
               "one_off_date" => "morgen",
               "monthly_amount" => nil
             }) == adjustments(%{})
    end
  end
end
