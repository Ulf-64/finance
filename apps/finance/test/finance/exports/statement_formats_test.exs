defmodule Finance.Exports.StatementFormatsTest do
  use ExUnit.Case, async: true

  alias Finance.Exports.Camt053
  alias Finance.Exports.Mt940
  alias Finance.Exports.Ofx
  alias Finance.Exports.Statement
  alias Finance.Transaction

  @now ~U[2026-11-12 10:00:00Z]

  defp debit do
    %Transaction{
      id: 7,
      booking_date: ~D[2026-01-15],
      value_date: ~D[2026-01-16],
      payee: "Stadtwerke Köln",
      payer: "Max Mustermann",
      purpose: "Strom Abschlag Januar? & <Zähler 42>",
      transaction_type: "Lastschrift",
      iban: "DE89370400440532013000",
      amount: Decimal.new("-42.50"),
      creditor_id: "DE98ZZZ09999999999",
      mandate_reference: "M-12345",
      customer_reference: "K-67890"
    }
  end

  defp credit do
    %Transaction{
      id: 8,
      booking_date: ~D[2026-01-20],
      value_date: nil,
      payer: "Arbeitgeber GmbH",
      purpose: "Gehalt",
      transaction_type: "Gutschrift",
      iban: nil,
      amount: Decimal.new("2500.00")
    }
  end

  defp statement do
    %Statement{
      iban: "DE12500105170648489890",
      currency: "EUR",
      from: ~D[2026-01-01],
      to: ~D[2026-01-31],
      opening: Decimal.new("100.00"),
      closing: Decimal.new("2557.50"),
      transactions: [debit(), credit()]
    }
  end

  # Fails the test when `xml` is not well-formed.
  defp parse_xml!(xml) do
    {doc, _rest} = xml |> :binary.bin_to_list() |> :xmerl_scan.string(quiet: true)
    doc
  end

  describe "Ofx.export/2" do
    test "renders a well-formed OFX 2 statement with balances and transactions" do
      ofx = Ofx.export([statement()], @now)
      parse_xml!(ofx)

      assert ofx =~ ~s|<?OFX OFXHEADER="200" VERSION="211"|
      assert ofx =~ "<BANKID>50010517</BANKID><ACCTID>DE12500105170648489890</ACCTID>"
      assert ofx =~ "<DTSTART>20260101</DTSTART><DTEND>20260131</DTEND>"
      assert ofx =~ "<TRNTYPE>DIRECTDEBIT</TRNTYPE><DTPOSTED>20260115</DTPOSTED>"
      assert ofx =~ "<TRNAMT>-42.50</TRNAMT><FITID>7</FITID><NAME>Stadtwerke Köln</NAME>"
      assert ofx =~ "<TRNTYPE>CREDIT</TRNTYPE>"
      assert ofx =~ "&lt;Zähler 42&gt;"
      assert ofx =~ "<LEDGERBAL><BALAMT>2557.50</BALAMT><DTASOF>20260131</DTASOF></LEDGERBAL>"
    end
  end

  describe "Mt940.export/1" do
    test "renders one message with opening/closing balance and structured :86:" do
      mt940 = Mt940.export([statement()])
      lines = String.split(mt940, "\r\n", trim: true)

      assert Enum.take(lines, 4) == [
               ":20:STARTUMS",
               ":25:DE12500105170648489890",
               ":28C:00001",
               ":60F:C251231EUR100,00"
             ]

      assert ":61:2601160115D42,50NDDTK-67890" in lines
      assert ":61:2601200120C2500,00NTRFNONREF" in lines
      assert Enum.take(lines, -2) == [":62F:C260131EUR2557,50", "-"]
      assert Enum.all?(lines, &(String.length(&1) <= 65))

      details = mt940 |> String.split(":86:") |> Enum.at(1) |> String.replace("\r\n", "")
      assert details =~ ~r/^105\?00Lastschrift\?20MREF\+M-12345 CRED\+DE98ZZZ/
      assert details =~ "?31DE89370400440532013000?32Stadtwerke Koeln"
      # `?` from the purpose would break the subfield structure
      refute details =~ "Januar?"
      assert mt940 =~ ~r/\A[\x20-\x7E\r\n]*\z/
    end

    test "renders a debit opening balance with D" do
      mt940 = Mt940.export([%{statement() | opening: Decimal.new("-5.00")}])
      assert mt940 =~ ":60F:D251231EUR5,00"
    end
  end

  describe "Camt053.export/2" do
    test "renders a well-formed camt.053.001.02 document" do
      camt = Camt053.export([statement()], @now)
      parse_xml!(camt)

      assert camt =~ ~s|xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02"|
      assert camt =~ "<Acct><Id><IBAN>DE12500105170648489890</IBAN></Id><Ccy>EUR</Ccy></Acct>"

      assert camt =~
               ~s|<Cd>PRCD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">100.00</Amt><CdtDbtInd>CRDT</CdtDbtInd><Dt><Dt>2025-12-31</Dt>|

      assert camt =~ ~s|<Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">2557.50</Amt>|
      assert camt =~ ~s|<Amt Ccy="EUR">42.50</Amt><CdtDbtInd>DBIT</CdtDbtInd>|
      assert camt =~ "<Cd>NDDT+105</Cd>"
      assert camt =~ "<MndtId>M-12345</MndtId>"
      assert camt =~ "<Cdtr><Nm>Stadtwerke Köln</Nm><Id><PrvtId><Othr><Id>DE98ZZZ09999999999</Id>"
      assert camt =~ "<CdtrAcct><Id><IBAN>DE89370400440532013000</IBAN></Id></CdtrAcct>"
      assert camt =~ "<Dbtr><Nm>Arbeitgeber GmbH</Nm></Dbtr>"
      # A missing value date falls back to the booking date
      assert camt =~ "<BookgDt><Dt>2026-01-20</Dt></BookgDt><ValDt><Dt>2026-01-20</Dt></ValDt>"
    end

    test "uses a non-IBAN account id for transactions without account" do
      camt = Camt053.export([%{statement() | iban: nil}], @now)
      assert camt =~ "<Acct><Id><Othr><Id>UNASSIGNED</Id></Othr></Id>"
    end
  end
end
