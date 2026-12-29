defmodule Finance.Payments.SmartPasteTest do
  use ExUnit.Case, async: true

  alias Finance.Payments.SmartPaste

  test "parses a labelled invoice block" do
    text = """
    Empfänger: E. Breuninger GmbH & Co.
    Bank: DZ-Bank Frankfurt
    IBAN: DE03 5006 0400 0000 1320 00
    BIC: GENODEFFXXX
    Verwendungszweck: DE248133510
    """

    assert SmartPaste.parse(text) ==
             {:ok,
              %{
                "creditor_name" => "E. Breuninger GmbH & Co.",
                "creditor_iban" => "DE03500604000000132000",
                "creditor_bic" => "GENODEFFXXX",
                "remittance" => "DE248133510"
              }}
  end

  test "reads values on the line after the label and tab-separated values" do
    text =
      "Kontoinhaber\nVermieter GmbH\nIBAN\tDE02120300000000202051\nRechnungsbetrag:\t1.234,50 €"

    assert {:ok, attrs} = SmartPaste.parse(text)
    assert attrs["creditor_name"] == "Vermieter GmbH"
    assert attrs["creditor_iban"] == "DE02120300000000202051"
    assert attrs["amount"] == "1234.50"
  end

  test "finds IBAN and BIC inside a footer line" do
    text =
      "Sparkasse · IBAN DE02 1203 0000 0000 2020 51 · BIC BYLADEM1001 · USt-IdNr. DE123456789"

    assert {:ok, %{"creditor_iban" => "DE02120300000000202051", "creditor_bic" => "BYLADEM1001"}} =
             SmartPaste.parse(text)
  end

  test "rejects IBANs with wrong check digits" do
    assert SmartPaste.parse("IBAN: DE03 5006 0400 0000 1320 01") == :error
    assert SmartPaste.parse("Empfänger: Niemand") == :error
    assert SmartPaste.parse(nil) == :error
  end

  test "prefers the remittance label over the invoice number" do
    text = "Rechnungsnummer: R-1\nVerwendungszweck: Kd 42 R-1\nIBAN: DE02120300000000202051"
    assert {:ok, %{"remittance" => "Kd 42 R-1"}} = SmartPaste.parse(text)
  end

  test "parses amounts in German and English notation" do
    for {input, expected} <- [
          {"Betrag: 89,90 EUR", "89.90"},
          {"Amount: EUR 1,234.56", "1234.56"},
          {"Zu zahlen: 1.200 €", "1200.00"},
          {"Summe: 12.5", "12.50"}
        ] do
      assert {:ok, %{"amount" => ^expected}} =
               SmartPaste.parse(input <> "\nIBAN: DE02120300000000202051")
    end
  end
end
