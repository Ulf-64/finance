defmodule Finance.Transactions.BookingAnomalyDetectorTest do
  use ExUnit.Case, async: true

  alias Finance.Transactions.BookingAnomalyDetector

  defp tx(date, amount, payee \\ "Stadtwerke", attrs \\ %{}) do
    Map.merge(
      %{
        id: System.unique_integer([:positive]),
        booking_date: date,
        amount: Decimal.new(amount),
        payee: payee,
        payer: "Max Mustermann",
        purpose: "purpose",
        iban: nil
      },
      attrs
    )
  end

  describe "detect/2" do
    test "empty input returns an empty list" do
      assert BookingAnomalyDetector.detect([]) == []
    end

    test "needs at least 3 earlier bookings of the same counterparty" do
      transactions =
        for date <- [~D[2026-05-01], ~D[2026-05-02], ~D[2026-05-03]] do
          tx(date, "-100")
        end

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "flags a doubled amount as :high" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-240")
      ]

      assert [anomaly] = BookingAnomalyDetector.detect(transactions)
      assert anomaly.severity == :high
      assert anomaly.counterparty == "Stadtwerke"
      assert Decimal.equal?(anomaly.amount, Decimal.new("240"))
      assert Decimal.equal?(anomaly.median_amount, Decimal.new("100.00"))
      assert anomaly.ratio == 2.4
      assert anomaly.delta_pct == 140.0
      assert anomaly.occurrences == 3
      assert anomaly.transaction.booking_date == ~D[2026-04-01]
    end

    test "flags a 1.6× amount as :medium" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-160")
      ]

      assert [%{severity: :medium, delta_pct: 60.0}] = BookingAnomalyDetector.detect(transactions)
    end

    test "does not flag a rise below 1.5×" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-140")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "does not flag a cheaper booking" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-50")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "ignores increases below the materiality floor" do
      transactions = [
        tx(~D[2026-01-01], "-10"),
        tx(~D[2026-02-01], "-10"),
        tx(~D[2026-03-01], "-10"),
        tx(~D[2026-04-01], "-22")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "ignores a spike outside the freshness window" do
      transactions = [
        tx(~D[2025-10-01], "-100"),
        tx(~D[2025-11-01], "-100"),
        tx(~D[2025-12-01], "-100"),
        tx(~D[2026-01-10], "-240"),
        tx(~D[2026-06-01], "-100")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "anchors the freshness window on the newest booking overall, not per counterparty" do
      # Stadtwerke stopped charging a year ago; its last booking was a spike.
      # Netflix keeps the data current, so that spike is stale.
      transactions = [
        tx(~D[2025-01-01], "-100"),
        tx(~D[2025-02-01], "-100"),
        tx(~D[2025-03-01], "-100"),
        tx(~D[2025-04-01], "-240"),
        tx(~D[2026-05-01], "-30", "Netflix"),
        tx(~D[2026-06-01], "-30", "Netflix")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "honours an explicit :as_of" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-240")
      ]

      assert [_anomaly] = BookingAnomalyDetector.detect(transactions, as_of: ~D[2026-04-01])
      assert BookingAnomalyDetector.detect(transactions, as_of: ~D[2026-12-01]) == []
    end

    test "ignores a deviation within the normal swing of an irregular series" do
      transactions = [
        tx(~D[2026-01-01], "-50"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-150"),
        tx(~D[2026-04-01], "-200"),
        tx(~D[2026-05-01], "-250")
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "compares only against earlier bookings, so the new price becomes the norm" do
      transactions = [
        tx(~D[2026-01-01], "-100"),
        tx(~D[2026-02-01], "-100"),
        tx(~D[2026-03-01], "-100"),
        tx(~D[2026-04-01], "-240"),
        tx(~D[2026-05-01], "-240"),
        tx(~D[2026-06-01], "-240")
      ]

      assert [anomaly] = BookingAnomalyDetector.detect(transactions)
      assert anomaly.transaction.booking_date == ~D[2026-04-01]
    end

    test "keeps different counterparties apart" do
      transactions = [
        tx(~D[2026-01-01], "-100", "Stadtwerke"),
        tx(~D[2026-02-01], "-100", "Stadtwerke"),
        tx(~D[2026-03-01], "-100", "Stadtwerke"),
        tx(~D[2026-04-01], "-240", "Stadtwerke"),
        tx(~D[2026-01-01], "-30", "Netflix"),
        tx(~D[2026-02-01], "-30", "Netflix"),
        tx(~D[2026-03-01], "-30", "Netflix"),
        tx(~D[2026-04-01], "-30", "Netflix")
      ]

      assert [anomaly] = BookingAnomalyDetector.detect(transactions)
      assert anomaly.counterparty == "Stadtwerke"
    end

    test "ignores self-transfers between own accounts" do
      attrs = %{payee: "Jonas Hinrichs", payer: "Jonas Hinrichs", iban: "DE89370400440532002400"}

      transactions = [
        tx(~D[2026-01-01], "-100", "Jonas Hinrichs", attrs),
        tx(~D[2026-02-01], "-100", "Jonas Hinrichs", attrs),
        tx(~D[2026-03-01], "-100", "Jonas Hinrichs", attrs),
        tx(~D[2026-04-01], "-240", "Jonas Hinrichs", attrs)
      ]

      assert BookingAnomalyDetector.detect(transactions) == []
    end

    test "sorts high severity before medium, then by delta" do
      transactions = [
        tx(~D[2026-01-01], "-100", "A"),
        tx(~D[2026-02-01], "-100", "A"),
        tx(~D[2026-03-01], "-100", "A"),
        tx(~D[2026-04-01], "-160", "A"),
        tx(~D[2026-01-01], "-100", "B"),
        tx(~D[2026-02-01], "-100", "B"),
        tx(~D[2026-03-01], "-100", "B"),
        tx(~D[2026-04-01], "-300", "B")
      ]

      assert [first, second] = BookingAnomalyDetector.detect(transactions)
      assert first.counterparty == "B"
      assert first.severity == :high
      assert second.counterparty == "A"
      assert second.severity == :medium
    end
  end
end
