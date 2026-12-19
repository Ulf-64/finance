defmodule Finance.Transactions.MatchDetectorTest do
  use ExUnit.Case, async: true

  alias Finance.Transactions.MatchDetector

  defp tx(date, amount, attrs \\ %{}) do
    Map.merge(
      %{
        id: System.unique_integer([:positive]),
        booking_date: date,
        amount: Decimal.new(amount),
        payee: "Amazon",
        payer: "Amazon",
        purpose: "purpose",
        iban: nil,
        splitted: 0,
        split_key: nil
      },
      attrs
    )
  end

  describe "duplicates" do
    test "finds the same amount within a few days" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-50"), tx(~D[2026-01-03], "-50")])

      assert [candidate] = result.duplicates
      assert candidate.kind == :duplicate
      assert candidate.day_gap == 2
      assert Decimal.equal?(candidate.amount, Decimal.new("50"))
      assert result.refunds == []
    end

    test "finds the same amount booked a day apart with a different purpose" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-50", %{purpose: "Bestellung 1"}),
          tx(~D[2026-01-02], "-50", %{purpose: "Bestellung 2"})
        ])

      assert [_] = result.duplicates
    end

    test "ignores bookings more than 3 days apart" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-50"), tx(~D[2026-01-05], "-50")])
      assert result.duplicates == []
    end

    test "does not flag a weekly payment of the same amount" do
      result =
        MatchDetector.detect(
          for date <- [~D[2026-01-01], ~D[2026-01-08], ~D[2026-01-15]], do: tx(date, "-9.99")
        )

      assert result.duplicates == []
    end

    test "does not flag a habit of three or more same-amount bookings close together" do
      # The daily coffee: same merchant, same price, every working day.
      result =
        MatchDetector.detect(
          for day <- 5..9, do: tx(Date.new!(2026, 1, day), "-3.20", %{payee: "Bäcker"})
        )

      assert result.duplicates == []
    end

    test "ignores transfers between own accounts" do
      own = %{payee: "Jonas Hinrichs", payer: "Jonas Hinrichs"}

      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-500", own),
          tx(~D[2026-01-02], "-500", own),
          tx(~D[2026-01-20], "500", own)
        ])

      assert result.duplicates == []
      assert result.refunds == []
    end

    test "skips an excluded pair" do
      a = tx(~D[2026-01-01], "-50")
      b = tx(~D[2026-01-02], "-50")
      pair = if a.id < b.id, do: {a.id, b.id}, else: {b.id, a.id}

      assert MatchDetector.detect([a, b], exclude: MapSet.new([pair])).duplicates == []
    end

    test "ignores different amounts" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-50"), tx(~D[2026-01-02], "-49.99")])
      assert result.duplicates == []
    end

    test "does not treat a payment and an incoming booking as duplicates" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-50"), tx(~D[2026-01-02], "50")])

      assert result.duplicates == []
      assert [_] = result.refunds
    end

    test "does not pair two parts of the same split" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-50", %{splitted: 2, split_key: 7}),
          tx(~D[2026-01-01], "-50", %{splitted: 2, split_key: 7})
        ])

      assert result.duplicates == []
    end

    test "ignores split parents" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-50", %{splitted: 1}),
          tx(~D[2026-01-01], "-50", %{splitted: 1})
        ])

      assert result.duplicates == []
    end

    test "pairs bookings across a month boundary in calendar order" do
      # Day-of-month order (1 < 30) is the reverse of calendar order here.
      earlier = tx(~D[2026-01-30], "-50")
      later = tx(~D[2026-02-01], "-50")

      assert [candidate] = MatchDetector.detect([later, earlier]).duplicates
      assert candidate.transaction.id == earlier.id
      assert candidate.match.id == later.id
      assert candidate.day_gap == 2
    end

    test "ignores bookings more than 3 days apart across a month boundary" do
      result = MatchDetector.detect([tx(~D[2026-01-28], "-50"), tx(~D[2026-02-02], "-50")])

      assert result.duplicates == []
    end

    test "sorts by date gap" do
      zalando = %{payee: "Zalando", payer: "Zalando"}

      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-50"),
          tx(~D[2026-01-03], "-50"),
          tx(~D[2026-01-01], "-80", zalando),
          tx(~D[2026-01-02], "-80", zalando)
        ])

      assert Enum.map(result.duplicates, & &1.day_gap) == [1, 2]
    end
  end

  describe "refunds" do
    test "matches a full reimbursement to the expense" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-100"), tx(~D[2026-01-20], "100")])

      assert [candidate] = result.refunds
      assert candidate.kind == :refund
      assert candidate.day_gap == 19
      assert candidate.transaction.booking_date == ~D[2026-01-01]
      assert candidate.match.booking_date == ~D[2026-01-20]
    end

    test "matches a partial reimbursement" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-100"), tx(~D[2026-01-20], "40")])
      assert [%{amount: amount}] = result.refunds
      assert Decimal.equal?(amount, Decimal.new("40"))
    end

    test "ignores a reimbursement that arrives before the expense" do
      result = MatchDetector.detect([tx(~D[2026-01-10], "-100"), tx(~D[2026-01-01], "100")])
      assert result.refunds == []
    end

    test "ignores an incoming booking larger than the expense" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-50"), tx(~D[2026-01-20], "100")])
      assert result.refunds == []
    end

    test "ignores negligible partial amounts" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-100"), tx(~D[2026-01-20], "4")])
      assert result.refunds == []
    end

    test "ignores reimbursements older than 120 days" do
      result = MatchDetector.detect([tx(~D[2026-01-01], "-100"), tx(~D[2026-05-02], "100")])
      assert result.refunds == []
    end

    test "picks the closest matching expense" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-100"),
          tx(~D[2026-02-01], "-100"),
          tx(~D[2026-02-05], "100")
        ])

      assert [candidate] = result.refunds
      assert candidate.transaction.booking_date == ~D[2026-02-01]
      assert candidate.day_gap == 4
    end

    test "proposes the next-best expense once the best one is excluded" do
      older = tx(~D[2026-01-01], "-100")
      closer = tx(~D[2026-02-01], "-100")
      refund = tx(~D[2026-02-05], "100")
      pair = if closer.id < refund.id, do: {closer.id, refund.id}, else: {refund.id, closer.id}

      result = MatchDetector.detect([older, closer, refund], exclude: MapSet.new([pair]))

      assert [candidate] = result.refunds
      assert candidate.transaction.id == older.id
    end

    test "prefers a full reimbursement over a closer partial one" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-100"),
          tx(~D[2026-01-05], "-50"),
          tx(~D[2026-01-10], "50")
        ])

      assert [candidate] = result.refunds
      assert candidate.transaction.booking_date == ~D[2026-01-05]
    end

    test "only matches the same counterparty" do
      result =
        MatchDetector.detect([
          tx(~D[2026-01-01], "-100", %{payee: "Amazon", payer: "Amazon"}),
          tx(~D[2026-01-20], "100", %{payee: "Netflix", payer: "Netflix"})
        ])

      assert result.refunds == []
    end
  end
end
