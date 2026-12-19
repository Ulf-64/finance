defmodule Finance.Transactions.AnomalyDetectorTest do
  use ExUnit.Case, async: true

  alias Finance.Transactions.AnomalyDetector

  defp history(name, baseline, comparison) do
    %{
      group: %{name: name},
      baseline_spends: Enum.map(baseline, &Decimal.new(to_string(&1))),
      comparison_spend: Decimal.new(to_string(comparison))
    }
  end

  @comparison_month ~D[2026-04-01]

  describe "detect/2" do
    test "empty input returns empty list" do
      assert AnomalyDetector.detect([], @comparison_month) == []
    end

    test "stable spending → no anomaly" do
      h = history("Food", [100, 105, 95], 100)
      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "spike of +50% is flagged as :high severity" do
      h = history("Food", [100, 100, 100], 150)

      assert [a] = AnomalyDetector.detect([h], @comparison_month)
      assert a.severity == :high
      assert a.group.name == "Food"
      assert a.delta_pct == 50.0
      assert Decimal.equal?(a.baseline_avg, Decimal.new("100.00"))
      assert Decimal.equal?(a.comparison_spend, Decimal.new("150"))
      assert a.comparison_month == @comparison_month
    end

    test "spike of +30..50% is flagged as :medium severity" do
      h = history("Food", [100, 100, 100], 140)

      assert [a] = AnomalyDetector.detect([h], @comparison_month)
      assert a.severity == :medium
      assert a.delta_pct == 40.0
    end

    test "delta below threshold (+29%) is NOT flagged" do
      h = history("Food", [100, 100, 100], 129)
      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "delta exactly at +30% IS flagged (inclusive boundary)" do
      h = history("Food", [100, 100, 100], 130)
      assert [%{severity: :medium}] = AnomalyDetector.detect([h], @comparison_month)
    end

    test "spending below baseline is never flagged (only over-spending)" do
      h = history("Food", [100, 100, 100], 50)
      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "skips categories with fewer than 3 baseline months" do
      h = %{
        group: %{name: "New"},
        baseline_spends: [Decimal.new("100"), Decimal.new("100")],
        comparison_spend: Decimal.new("500")
      }

      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "skips when baseline average is zero (avoids div-by-zero / spurious alerts)" do
      h = history("Brand-new", [0, 0, 0], 100)
      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "skips when comparison spend is zero (under-, not over-spending)" do
      h = history("Stopped", [100, 100, 100], 0)
      assert AnomalyDetector.detect([h], @comparison_month) == []
    end

    test "averages over uneven baseline values correctly" do
      # baseline = (50 + 100 + 150) / 3 = 100; comparison 200 = +100%
      h = history("Uneven", [50, 100, 150], 200)

      [a] = AnomalyDetector.detect([h], @comparison_month)
      assert a.delta_pct == 100.0
      assert Decimal.equal?(a.baseline_avg, Decimal.new("100.00"))
    end

    test "sorts results: severity desc, then delta_pct desc" do
      medium_30 = history("M30", [100, 100, 100], 130)
      high_60 = history("H60", [100, 100, 100], 160)
      high_80 = history("H80", [100, 100, 100], 180)
      medium_45 = history("M45", [100, 100, 100], 145)

      result =
        AnomalyDetector.detect([medium_30, high_60, high_80, medium_45], @comparison_month)
        |> Enum.map(& &1.group.name)

      assert result == ["H80", "H60", "M45", "M30"]
    end
  end
end
