defmodule FinTS.SepaTest do
  use ExUnit.Case, async: true

  alias FinTS.Sepa

  @payment %{
    account_iban: "DE89370400440532013000",
    account_bic: "COBADEHDXXX",
    account_name: "Max Mustermann",
    creditor_iban: "DE02120300000000202051",
    creditor_bic: "BYLADEM1001",
    creditor_name: "REWE Markt GmbH",
    amount: "12.34",
    remittance: "Wocheneinkauf & Getränke",
    end_to_end_id: "E2E-123",
    requested_execution_date: ~D[2026-11-21]
  }

  test "builds a normal pain.001.003.03" do
    xml = Sepa.pain_001(@payment)

    assert xml =~ ~s(<Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.001.003.03")
    assert xml =~ "<PmtMtd>TRF</PmtMtd>"
    assert xml =~ "<InstdAmt Ccy=\"EUR\">12.34</InstdAmt>"
    assert xml =~ "<IBAN>DE89370400440532013000</IBAN>"
    assert xml =~ "<IBAN>DE02120300000000202051</IBAN>"
    assert xml =~ "<EndToEndId>E2E-123</EndToEndId>"
    assert xml =~ "Wocheneinkauf &amp; Getränke"
    refute xml =~ "LclInstrm"
  end

  test "instant uses pain.001.001.09 and INST" do
    xml = Sepa.pain_001(Map.put(@payment, :instant, true))

    assert xml =~ "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09"
    assert xml =~ "<LclInstrm><Cd>INST</Cd></LclInstrm>"
  end

  test "instant without a date uses the DK placeholder 1999-01-01" do
    xml = Sepa.pain_001(%{@payment | requested_execution_date: nil} |> Map.put(:instant, true))

    assert xml =~ "<ReqdExctnDt>1999-01-01</ReqdExctnDt>"
  end

  test "normal transfer without a date executes today" do
    xml = Sepa.pain_001(%{@payment | requested_execution_date: nil})

    assert xml =~ "<ReqdExctnDt>#{Date.to_iso8601(Date.utc_today())}</ReqdExctnDt>"
  end

  test "normalizes the amount and escapes values" do
    xml =
      Sepa.pain_001(%{
        @payment
        | amount: "7,5",
          creditor_name: ~s(A <B> & "C")
      })

    assert xml =~ "<InstdAmt Ccy=\"EUR\">7.50</InstdAmt>"
    assert xml =~ "A &lt;B&gt; &amp; &quot;C&quot;"
  end

  test "produces well-formed XML" do
    xml = Sepa.pain_001(@payment)

    assert {_document, _rest} =
             :xmerl_scan.string(String.to_charlist(xml), quiet: true, encoding: :latin1)
  end
end
