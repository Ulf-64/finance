defmodule Finance.Liquidity.ForecastTest do
  use ExUnit.Case, async: true

  alias Finance.Liquidity.Forecast

  @start ~D[2026-07-01]

  defp item(label, amount, cadence, next_due, source \\ :subscription) do
    %{
      label: label,
      amount: Decimal.new(to_string(amount)),
      cadence: cadence,
      next_due: next_due,
      source: source
    }
  end

  defp balance_on(forecast, date) do
    Enum.find_value(forecast.daily, fn p -> p.date == date && p.balance end)
  end

  describe "project/4 without events" do
    test "keeps the opening balance flat across the horizon" do
      f = Forecast.project([], Decimal.new("1000"), @start, 30)

      assert f.start_date == @start
      assert f.end_date == ~D[2026-07-30]
      assert f.events == []
      assert length(f.daily) == 30
      assert Decimal.equal?(f.closing_balance, Decimal.new("1000"))
      assert Decimal.equal?(f.low_point.balance, Decimal.new("1000"))
      assert f.low_point.date == @start
    end
  end

  describe "project/4 event generation" do
    test "repeats a monthly item for every occurrence in the window" do
      items = [item("Miete", -900, :monthly, ~D[2026-07-05])]
      f = Forecast.project(items, Decimal.new("3000"), @start, 90)

      assert Enum.map(f.events, & &1.date) == [~D[2026-07-05], ~D[2026-08-05], ~D[2026-09-05]]
      assert Decimal.equal?(f.closing_balance, Decimal.new("300"))
      assert Decimal.equal?(f.total_expenses, Decimal.new("-2700"))
      assert Decimal.equal?(f.total_income, Decimal.new("0"))
    end

    test "stops at the horizon and never emits an event past end_date" do
      items = [item("Miete", -900, :monthly, ~D[2026-07-05])]
      f = Forecast.project(items, Decimal.new("3000"), @start, 30)

      assert Enum.map(f.events, & &1.date) == [~D[2026-07-05]]
      refute Enum.any?(f.events, &Date.after?(&1.date, f.end_date))
    end

    test "an item first due after the horizon produces no events" do
      items = [item("KFZ-Versicherung", -420, :annual, ~D[2027-01-01])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 90)

      assert f.events == []
    end

    test "each cadence advances by its own interval" do
      for {cadence, second_due} <- [
            {:weekly, ~D[2026-07-08]},
            {:biweekly, ~D[2026-07-15]},
            {:monthly, ~D[2026-08-01]},
            {:quarterly, ~D[2026-10-01]}
          ] do
        f = Forecast.project([item("X", -10, cadence, @start)], Decimal.new("0"), @start, 120)
        assert Enum.at(f.events, 1).date == second_due, "cadence #{cadence}"
      end
    end

    test "a one-off item appears exactly once" do
      items = [item("Sondertilgung", -5000, :once, ~D[2026-07-10])]
      f = Forecast.project(items, Decimal.new("6000"), @start, 365)

      assert [event] = f.events
      assert event.date == ~D[2026-07-10]
      assert Decimal.equal?(f.closing_balance, Decimal.new("1000"))
    end

    test "a one-off outside the window is dropped" do
      items = [item("Kauf", -500, :once, ~D[2026-06-10])]
      assert Forecast.project(items, Decimal.new("1000"), @start, 30).events == []
    end

    test "an end date caps a series" do
      item =
        item("Dauerauftrag", -100, :monthly, ~D[2026-07-01])
        |> Map.put(:until, ~D[2026-08-15])

      f = Forecast.project([item], Decimal.new("1000"), @start, 120)

      assert Enum.map(f.events, & &1.date) == [~D[2026-07-01], ~D[2026-08-01]]
    end

    test "a month-end due date clamps in short months but returns to the 31st" do
      items = [item("Miete", -900, :monthly, ~D[2026-08-31])]
      f = Forecast.project(items, Decimal.new("5000"), ~D[2026-08-01], 100)

      assert Enum.map(f.events, & &1.date) == [~D[2026-08-31], ~D[2026-09-30], ~D[2026-10-31]]
    end

    test "an anchor keeps the day of month when the next due date was clamped" do
      # A standing order for the 31st whose next run already fell on the 30th.
      item =
        item("Dauerauftrag", -100, :monthly, ~D[2026-09-30])
        |> Map.put(:anchor, ~D[2026-08-31])

      f = Forecast.project([item], Decimal.new("1000"), ~D[2026-09-01], 100)

      assert Enum.map(f.events, & &1.date) == [~D[2026-09-30], ~D[2026-10-31], ~D[2026-11-30]]
    end
  end

  describe "project/4 running balance" do
    test "applies events in date order and carries the balance forward" do
      items = [
        item("Gehalt", 2500, :monthly, ~D[2026-07-28]),
        item("Miete", -900, :monthly, ~D[2026-07-05])
      ]

      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert [rent, salary] = f.events
      assert rent.label == "Miete"
      assert Decimal.equal?(rent.balance_after, Decimal.new("100"))
      assert salary.label == "Gehalt"
      assert Decimal.equal?(salary.balance_after, Decimal.new("2600"))
    end

    test "applies expenses before income on the same day — the pessimistic reading" do
      items = [
        item("Gehalt", 2500, :monthly, ~D[2026-07-10]),
        item("Miete", -900, :monthly, ~D[2026-07-10])
      ]

      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert Enum.map(f.events, & &1.label) == ["Miete", "Gehalt"]
    end

    test "daily balances change on the event day and stay flat in between" do
      items = [item("Miete", -900, :monthly, ~D[2026-07-05])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert Decimal.equal?(balance_on(f, ~D[2026-07-04]), Decimal.new("1000"))
      assert Decimal.equal?(balance_on(f, ~D[2026-07-05]), Decimal.new("100"))
      assert Decimal.equal?(balance_on(f, ~D[2026-07-06]), Decimal.new("100"))
    end

    test "low point is the trough, not the closing balance" do
      items = [
        item("Miete", -900, :monthly, ~D[2026-07-05]),
        item("Gehalt", 2500, :monthly, ~D[2026-07-28])
      ]

      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert f.low_point.date == ~D[2026-07-05]
      assert Decimal.equal?(f.low_point.balance, Decimal.new("100"))
      assert Decimal.equal?(f.closing_balance, Decimal.new("2600"))
    end

    test "low point reports the earliest date when the trough repeats" do
      items = [item("Miete", -900, :monthly, ~D[2026-07-05])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert f.low_point.date == ~D[2026-07-05]
    end

    test "the trough can be negative" do
      items = [item("Miete", -1500, :monthly, ~D[2026-07-05])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert Decimal.negative?(f.low_point.balance)
      assert Decimal.equal?(f.low_point.balance, Decimal.new("-500"))
    end
  end

  describe "project/4 overdue handling" do
    test "a due date just before the window lands on day one and is flagged" do
      items = [item("Miete", -900, :monthly, ~D[2026-06-25])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 31)

      assert [overdue | _] = f.events
      assert overdue.overdue
      assert overdue.date == @start
      assert overdue.due_date == ~D[2026-06-25]
      assert Decimal.equal?(balance_on(f, @start), Decimal.new("100"))
    end

    test "the series continues on its own schedule after an overdue occurrence" do
      items = [item("Miete", -900, :monthly, ~D[2026-06-25])]
      f = Forecast.project(items, Decimal.new("5000"), @start, 62)

      assert Enum.map(f.events, & &1.due_date) == [
               ~D[2026-06-25],
               ~D[2026-07-25],
               ~D[2026-08-25]
             ]

      assert Enum.map(f.events, & &1.overdue) == [true, false, false]
    end

    test "an item more than one full interval overdue is dropped as ended" do
      items = [item("Altes Abo", -30, :monthly, ~D[2026-05-20])]
      f = Forecast.project(items, Decimal.new("1000"), @start, 90)

      assert f.events == []
      assert Decimal.equal?(f.closing_balance, Decimal.new("1000"))
    end

    test "a stale annual item is dropped only once a full year has passed" do
      recent = [item("Versicherung", -420, :annual, ~D[2026-03-01])]
      ancient = [item("Versicherung", -420, :annual, ~D[2024-03-01])]

      assert [%{overdue: true}] = Forecast.project(recent, Decimal.new("0"), @start, 30).events
      assert Forecast.project(ancient, Decimal.new("0"), @start, 30).events == []
    end
  end

  describe "next_due/2" do
    test "advances by one interval per cadence" do
      assert Forecast.next_due(~D[2026-07-01], :biweekly) == ~D[2026-07-15]
      assert Forecast.next_due(~D[2026-07-01], :monthly) == ~D[2026-08-01]
      assert Forecast.next_due(~D[2026-07-01], :quarterly) == ~D[2026-10-01]
      assert Forecast.next_due(~D[2026-07-01], :semi_annual) == ~D[2027-01-01]
      assert Forecast.next_due(~D[2026-07-01], :annual) == ~D[2027-07-01]
    end
  end
end
