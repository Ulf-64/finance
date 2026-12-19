defmodule Finance.Transactions.CsvExporterTest do
  use ExUnit.Case, async: true

  alias Finance.Transactions.CsvExporter

  defp tx(overrides \\ %{}) do
    base = %Finance.Transaction{
      booking_date: ~D[2026-01-15],
      value_date: ~D[2026-01-16],
      status: "Gebucht",
      payer: nil,
      payee: "Stadtwerke",
      purpose: "Strom",
      transaction_type: "Lastschrift",
      iban: "DE89370400440532013000",
      amount: Decimal.new("-42.50"),
      creditor_id: "DE98ZZZ09999999999",
      mandate_reference: "M-12345",
      customer_reference: "K-67890",
      group: nil
    }

    struct(base, overrides)
  end

  describe "export/1" do
    test "empty input returns empty string" do
      assert CsvExporter.export([]) == ""
    end

    test "renders header + a single transaction row in DKB layout" do
      csv = CsvExporter.export([tx()])
      [header, row] = String.split(csv, "\n", trim: true)

      assert header ==
               "Buchungsdatum;Wertstellung;Status;Zahlungspflichtige*r;Zahlungsempfänger*in;Verwendungszweck;Umsatztyp;IBAN;Betrag (€);Gläubiger-ID;Mandatsreferenz;Kundenreferenz;Kategorie;Originalbetrag;Originalbetrag Währung;Umrechnungskurs;Gebühren;Gebühren Währung"

      assert row ==
               "15.01.2026;16.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89370400440532013000;-42,50;DE98ZZZ09999999999;M-12345;K-67890;;;;;;"
    end

    test "renders nil fields as empty cells" do
      t = tx(%{value_date: nil, payer: nil, purpose: nil, iban: nil})
      csv = CsvExporter.export([t])
      [_header, row] = String.split(csv, "\n", trim: true)

      # value_date, payer, purpose, iban all blank
      assert row =~ "15.01.2026;;Gebucht;;Stadtwerke;;Lastschrift;;-42,50"
    end

    test "amounts use comma as decimal mark, no thousands separator" do
      t = tx(%{amount: Decimal.new("-1234.56")})
      csv = CsvExporter.export([t])
      assert csv =~ ";-1234,56;"

      t = tx(%{amount: Decimal.new("2500.00")})
      csv = CsvExporter.export([t])
      assert csv =~ ";2500,00;"
    end

    test "includes the resolved category when group is preloaded" do
      group = %Finance.TransactionGroup{name: "Versorger"}
      t = tx(%{group: group})

      csv = CsvExporter.export([t])
      assert csv =~ ";Versorger;"
    end

    test "exports the foreign-currency side" do
      t =
        tx(%{
          original_amount: Decimal.new("50.00"),
          original_currency: "USD",
          exchange_rate: Decimal.new("1.0812"),
          charges: Decimal.new("1.50"),
          charges_currency: "EUR"
        })

      csv = CsvExporter.export([t])
      assert csv =~ ";50,00;USD;1,0812;1,50;EUR"
    end

    test "renders multiple rows in the order given (no implicit sorting)" do
      a = tx(%{booking_date: ~D[2026-01-15], purpose: "alpha"})
      b = tx(%{booking_date: ~D[2026-02-15], purpose: "beta"})

      csv = CsvExporter.export([a, b])
      [_, ra, rb] = String.split(csv, "\n", trim: true)
      assert ra =~ "alpha"
      assert rb =~ "beta"
    end

    test "quotes fields containing the separator so re-import doesn't split them" do
      t = tx(%{purpose: "Miete; Strom"})
      csv = CsvExporter.export([t])

      # NimbleCSV must quote-wrap the field
      assert csv =~ ~s|;"Miete; Strom";|
    end

    test "escapes embedded quotes by doubling them" do
      t = tx(%{purpose: ~s(Foo "bar" baz)})
      csv = CsvExporter.export([t])

      # CSV escapes double-quote as two double-quotes
      assert csv =~ ~s|;"Foo ""bar"" baz";|
    end
  end
end
