defmodule FinanceWeb.FormatTest do
  use ExUnit.Case, async: true
  doctest FinanceWeb.Format

  alias FinanceWeb.Format

  describe "amount/1" do
    test "nil renders as em-dash" do
      assert Format.amount(nil) == "—"
    end

    test "small positive: comma decimal, no thousands separator" do
      assert Format.amount(Decimal.new("42.5")) == "42,50 €"
    end

    test "small negative: keeps sign" do
      assert Format.amount(Decimal.new("-9.99")) == "-9,99 €"
    end

    test "thousands separator inserted from the right" do
      assert Format.amount(Decimal.new("1234.56")) == "1.234,56 €"
      assert Format.amount(Decimal.new("12345.67")) == "12.345,67 €"
      assert Format.amount(Decimal.new("1234567.89")) == "1.234.567,89 €"
    end

    test "always two decimal places, even for whole numbers" do
      assert Format.amount(Decimal.new("100")) == "100,00 €"
      assert Format.amount(Decimal.new("0")) == "0,00 €"
    end

    test "rounds to two places (banker-half-up)" do
      assert Format.amount(Decimal.new("0.005")) == "0,01 €"
      assert Format.amount(Decimal.new("1.999")) == "2,00 €"
    end

    test "large negative with thousands" do
      assert Format.amount(Decimal.new("-1234.50")) == "-1.234,50 €"
    end
  end

  describe "signed_amount/1" do
    test "positive gets a leading +" do
      assert Format.signed_amount(Decimal.new("2500")) == "+2.500,00 €"
    end

    test "negative is unchanged from amount/1" do
      assert Format.signed_amount(Decimal.new("-9.99")) == "-9,99 €"
    end

    test "zero gets +0,00 €" do
      assert Format.signed_amount(Decimal.new("0")) == "+0,00 €"
    end

    test "nil renders as em-dash" do
      assert Format.signed_amount(nil) == "—"
    end
  end
end
