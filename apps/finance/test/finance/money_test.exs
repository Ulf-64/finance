defmodule Finance.MoneyTest do
  use ExUnit.Case, async: true

  doctest Finance.Money

  alias Finance.Money

  describe "format/1" do
    test "groups thousands and always shows two decimals" do
      assert Money.format(Decimal.new("1234567.5")) == "1.234.567,50 €"
      assert Money.format(Decimal.new("0")) == "0,00 €"
      assert Money.format(Decimal.new("-0.005")) == "-0,01 €"
    end
  end

  describe "format_signed/1" do
    test "keeps the sign explicit in both directions" do
      assert Money.format_signed(Decimal.new("0")) == "+0,00 €"
      assert Money.format_signed(Decimal.new("-1200")) == "-1.200,00 €"
    end
  end

  describe "format_percent/1" do
    test "rounds to one decimal and marks the direction" do
      assert Money.format_percent(-12.34) == "-12,3 %"
      assert Money.format_percent(0.0) == "0,0 %"
    end
  end

  describe "month_label/1 and date/1" do
    test "render German long month and short date" do
      assert Money.month_label(~D[2026-12-01]) == "Dezember 2026"
      assert Money.date(~D[2026-01-05]) == "05.01.2026"
    end
  end
end
