defmodule FinTS.CamtTest do
  use ExUnit.Case, async: true

  alias FinTS.Camt

  @camt_08 Path.join(__DIR__, "../fixtures/camt/camt_052_001_08.xml")
  @camt_02 Path.join(__DIR__, "../fixtures/camt/camt_052_001_02.xml")

  test "parses booked entries of camt.052.001.08" do
    assert {:ok, [credit, debit, pending]} = @camt_08 |> File.read!() |> Camt.parse()

    assert credit.external_id == "SVC-CREDIT/1"
    assert credit.amount == Decimal.new("66.97")
    assert credit.currency == "EUR"
    assert credit.booking_date == ~D[2026-11-06]
    assert credit.payer == "MAX MUSTERMANN"
    assert credit.payee == nil
    assert credit.iban == "DE89370400440532013000"
    assert credit.purpose == "Sparplan\nNovember"
    assert credit.end_to_end_reference == "E2E-1"

    assert debit.amount == Decimal.new("-12.50")
    assert debit.payee == "REWE"
    assert debit.payer == nil
    assert debit.value_date == ~D[2026-11-11]
    assert debit.end_to_end_reference == nil
    assert String.starts_with?(debit.external_id, "camt:")

    assert pending.amount == Decimal.new("-5.00")
    assert pending.status == :pending
    assert pending.booking_date == ~D[2026-11-12]
  end

  test "returns pending entries with status PDNG" do
    assert {:ok, transactions} = @camt_08 |> File.read!() |> Camt.parse()
    assert Enum.any?(transactions, &(&1.amount == Decimal.new("-5.00") and &1.status == :pending))
  end

  test "keeps the fallback external id stable" do
    {:ok, first} = @camt_08 |> File.read!() |> Camt.parse()
    {:ok, second} = @camt_08 |> File.read!() |> Camt.parse()

    assert Enum.at(first, 1).external_id == Enum.at(second, 1).external_id
  end

  test "parses party names of camt.052.001.02" do
    assert {:ok, [transaction]} = @camt_02 |> File.read!() |> Camt.parse()

    assert transaction.amount == Decimal.new("-7.10")
    assert transaction.payee == "Stadtwerke"
    assert transaction.external_id == "OLD-1"
  end

  test "keeps identical entries with distinct external ids" do
    xml = """
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.052.001.02">
      <BkToCstmrAcctRpt>
        <Rpt>
          <Ntry>
            <Amt Ccy="EUR">10.00</Amt>
            <CdtDbtInd>DBIT</CdtDbtInd>
            <Sts><Cd>BOOK</Cd></Sts>
            <BookgDt><Dt>2026-11-23</Dt></BookgDt>
            <NtryDtls><TxDtls><RmtInf><Ustrd>Sparplan</Ustrd></RmtInf></TxDtls></NtryDtls>
          </Ntry>
          <Ntry>
            <Amt Ccy="EUR">10.00</Amt>
            <CdtDbtInd>DBIT</CdtDbtInd>
            <Sts><Cd>BOOK</Cd></Sts>
            <BookgDt><Dt>2026-11-23</Dt></BookgDt>
            <NtryDtls><TxDtls><RmtInf><Ustrd>Sparplan</Ustrd></RmtInf></TxDtls></NtryDtls>
          </Ntry>
        </Rpt>
      </BkToCstmrAcctRpt>
    </Document>
    """

    assert {:ok, [first, second]} = Camt.parse(xml)
    refute first.external_id == second.external_id
    assert second.external_id == first.external_id <> "/2"
  end

  test "rejects malformed XML" do
    assert {:error, _reason} = Camt.parse("<Document>")
  end
end
