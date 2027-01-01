defmodule FinTS.Mt940Test do
  use ExUnit.Case, async: true

  alias FinTS.Mt940

  @booked """
  :20:STARTUMSE
  :25:DE89370400440532013000
  :28C:1/1
  :60F:C261101EUR100,00
  :61:2611061106CR66,97NTRFNONREF//SVC-CREDIT/1
  :86:?00GUTSCHRIFT?20EREF+E2E-1?21Sparplan?22November?32MAX MUSTERMANN
  :61:2611091109DR12,50NTRFNONREF//REF-2
  :86:?00KARTENZAHLUNG?32REWE?20Wocheneinkauf
  :62F:C261117EUR154,47
  """

  @pending """
  :20:STARTUMSE
  :25:DE89370400440532013000
  :28C:1/1
  :60F:C261117EUR154,47
  :61:2611181118DR5,00NTRFNONREF
  :86:?00VORGEMERKT?32REWE?20Wocheneinkauf
  :62F:C261117EUR154,47
  """

  test "parses booked MT940 entries" do
    assert {:ok, [credit, debit]} = Mt940.parse(@booked)

    assert credit.external_id == "SVC-CREDIT/1"
    assert credit.booking_date == ~D[2026-11-06]
    assert credit.value_date == ~D[2026-11-06]
    assert credit.amount == Decimal.new("66.97")
    assert credit.currency == "EUR"
    assert credit.payer == "MAX MUSTERMANN"
    assert credit.payee == nil
    assert credit.end_to_end_reference == "E2E-1"
    assert credit.status == :booked

    assert debit.external_id == "REF-2"
    assert debit.amount == Decimal.new("-12.50")
    assert debit.payee == "REWE"
    assert debit.payer == nil
    assert debit.purpose == "Wocheneinkauf"
  end

  test "marks the pending block as PDNG" do
    assert {:ok, [pending]} = Mt940.parse(@pending, :pending)

    assert pending.status == :pending
    assert pending.amount == Decimal.new("-5.00")
    assert String.starts_with?(pending.external_id, "mt940:")
  end

  test "takes the entry date's year from the value date across the year end" do
    assert {:ok, [forward, backward]} =
             Mt940.parse(":61:2612310102DR1,00NTRFNONREF\n:61:2701021231DR2,00NTRFNONREF\n")

    assert forward.value_date == ~D[2026-12-31]
    assert forward.booking_date == ~D[2027-01-02]
    assert backward.value_date == ~D[2027-01-02]
    assert backward.booking_date == ~D[2026-12-31]
  end

  test "keeps a missing currency and year usable" do
    assert {:ok, [transaction]} =
             Mt940.parse(":61:2611061106CR1,00NTRFNONREF\n")

    assert transaction.currency == "EUR"
    assert transaction.amount == Decimal.new("1.00")
    assert transaction.booking_date == ~D[2026-11-06]
  end

  test "does not invent transactions for an empty block" do
    assert {:ok, []} = Mt940.parse("")
  end
end
