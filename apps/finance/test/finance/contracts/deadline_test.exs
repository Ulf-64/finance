defmodule Finance.Contracts.DeadlineTest do
  use ExUnit.Case, async: true

  alias Finance.Contract
  alias Finance.Contracts.Deadline

  defp contract(attrs), do: struct(%Contract{notice_basis: "term_end"}, attrs)

  describe "deadline/2" do
    test "counts back from the day after the end" do
      assert Deadline.deadline(~D[2027-04-30], 1) == ~D[2027-03-31]
      assert Deadline.deadline(~D[2027-03-31], 1) == ~D[2027-02-28]
      assert Deadline.deadline(~D[2027-12-31], 3) == ~D[2027-09-30]
      assert Deadline.deadline(~D[2027-06-15], 1) == ~D[2027-05-15]
      assert Deadline.deadline(~D[2027-06-15], 0) == ~D[2027-06-15]
    end
  end

  describe "next/2 to the end of the term" do
    test "returns the deadline before the term end" do
      c = contract(ends_on: ~D[2027-12-31], notice_months: 3)

      assert Deadline.next(c, ~D[2027-01-10]) == %{
               deadline: ~D[2027-09-30],
               ends_on: ~D[2027-12-31]
             }

      assert Deadline.next(c, ~D[2027-09-30]) == %{
               deadline: ~D[2027-09-30],
               ends_on: ~D[2027-12-31]
             }
    end

    test "rolls a missed deadline into the renewed term" do
      c = contract(ends_on: ~D[2026-04-30], notice_months: 3, renewal_months: 12)

      assert Deadline.next(c, ~D[2026-12-30]) == %{
               deadline: ~D[2027-01-31],
               ends_on: ~D[2027-04-30]
             }

      assert Deadline.next(c, ~D[2027-02-01]) == %{
               deadline: ~D[2028-01-31],
               ends_on: ~D[2028-04-30]
             }
    end

    test "is nil once the deadline passed and nothing renews" do
      c = contract(ends_on: ~D[2027-03-31], notice_months: 1)

      assert Deadline.next(c, ~D[2027-03-01]) == nil
    end

    test "is nil without notice months or term end" do
      assert Deadline.next(contract(ends_on: ~D[2027-03-31]), ~D[2027-01-01]) == nil
      assert Deadline.next(contract(notice_months: 1), ~D[2027-01-01]) == nil
    end
  end

  describe "next/2 to the end of a month" do
    test "takes the next month end the notice still reaches" do
      c = contract(notice_basis: "month_end", notice_months: 1)

      assert Deadline.next(c, ~D[2027-02-10]) == %{
               deadline: ~D[2027-02-28],
               ends_on: ~D[2027-03-31]
             }

      assert Deadline.next(c, ~D[2027-02-28]) == %{
               deadline: ~D[2027-02-28],
               ends_on: ~D[2027-03-31]
             }

      assert Deadline.next(c, ~D[2027-03-01]) == %{
               deadline: ~D[2027-03-31],
               ends_on: ~D[2027-04-30]
             }
    end

    test "starts after the minimum term" do
      c = contract(notice_basis: "month_end", notice_months: 1, ends_on: ~D[2027-06-15])

      assert Deadline.next(c, ~D[2027-01-10]) == %{
               deadline: ~D[2027-05-31],
               ends_on: ~D[2027-06-30]
             }
    end
  end
end
