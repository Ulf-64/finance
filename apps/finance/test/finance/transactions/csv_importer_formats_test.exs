defmodule Finance.Transactions.CsvImporterFormatsTest do
  use Finance.DataCase, async: false

  alias Finance.Transactions
  alias Finance.Transactions.CsvImporter

  @moneymoney_header "Datum;Wertstellung;Kategorie;Name;Verwendungszweck;Konto;Bank;Betrag;Währung"

  @moneymoney_rows [
    "05.01.2026;05.01.2026;Lebensmittel;REWE;Wocheneinkauf;DE89370400440532013000;COBADEFFXXX;-42,50;EUR",
    "06.01.2026;06.01.2026;Gehalt;Arbeitgeber AG;Gehalt Januar;;;2.500,00;EUR"
  ]

  @hibiscus_header "#;Kontonummer;BLZ;Name des eigenen Kontos;Gegenkonto IBAN;Gegenkonto BIC;Gegenkonto;Betrag;Valuta;Datum;Verwendungszweck;Verwendungszweck 2;Saldo;Primanota;Kundenreferenz;Kategorie;Notiz;Weitere Verwendungszwecke;Art der Buchung;End-to-End ID;Kunden-/Mandatsreferenz"

  @hibiscus_row "1;123456789;12030000;DKB Giro;DE89370400440532013000;COBADEFFXXX;REWE;-42,50;05.01.2026;05.01.2026;Wocheneinkauf;Karte;-1000,00;123;K-1;Lebensmittel;Notiz;Zusatz;Kartenzahlung;E2E-1;M-1"

  defp csv(lines), do: Enum.join(lines, "\n") <> "\n"

  describe "MoneyMoney" do
    test "imports the German export", %{scope: scope} do
      result =
        CsvImporter.import(
          csv([@moneymoney_header | @moneymoney_rows]),
          user_id: scope.user.id
        )

      assert %{imported: 2, skipped: 0, errors: [], format: :moneymoney} = result

      debit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Wocheneinkauf"))
      assert debit.booking_date == ~D[2026-01-05]
      assert debit.value_date == ~D[2026-01-05]
      assert debit.payee == "REWE"
      assert debit.payer == nil
      assert debit.iban == "DE89370400440532013000"
      assert debit.currency == "EUR"
      assert Decimal.equal?(debit.amount, Decimal.new("-42.50"))

      credit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Gehalt Januar"))
      assert credit.payer == "Arbeitgeber AG"
      assert credit.payee == nil
      assert Decimal.equal?(credit.amount, Decimal.new("2500.00"))
    end

    test "imports the English export with comma delimiter", %{scope: scope} do
      csv = """
      Date,Value date,Category,Name,Purpose,Account,Bank,Amount,Currency
      2026-01-05,2026-01-05,Groceries,REWE,Weekly shop,DE89370400440532013000,COBADEFFXXX,-42.50,EUR
      """

      assert %{imported: 1, errors: [], format: :moneymoney} =
               CsvImporter.import(csv, user_id: scope.user.id)

      [transaction] = Transactions.list_transactions(scope)
      assert transaction.booking_date == ~D[2026-01-05]
      assert transaction.payee == "REWE"
      assert transaction.purpose == "Weekly shop"
      assert Decimal.equal?(transaction.amount, Decimal.new("-42.50"))
    end

    test "accepts German and English thousand separators", %{scope: scope} do
      csv =
        csv([
          @moneymoney_header,
          "05.01.2026;05.01.2026;A;X;DE-Wert;DE89;;-1.234,56;EUR",
          "06.01.2026;06.01.2026;B;Y;EN-Wert;DE89;;\"-1,234.56\";EUR"
        ])

      assert %{imported: 2, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)

      amounts =
        scope
        |> Transactions.list_transactions()
        |> Map.new(&{&1.purpose, &1.amount})

      assert Decimal.equal?(amounts["DE-Wert"], Decimal.new("-1234.56"))
      assert Decimal.equal?(amounts["EN-Wert"], Decimal.new("-1234.56"))
    end

    test "returns an empty result for a header-only file", %{scope: scope} do
      assert %{imported: 0, errors: [], format: :moneymoney} =
               CsvImporter.import(@moneymoney_header <> "\n", user_id: scope.user.id)
    end
  end

  describe "Hibiscus" do
    test "imports the default export", %{scope: scope} do
      assert %{imported: 1, errors: [], format: :hibiscus} =
               CsvImporter.import(csv([@hibiscus_header, @hibiscus_row]),
                 user_id: scope.user.id
               )

      [transaction] = Transactions.list_transactions(scope)
      assert transaction.booking_date == ~D[2026-01-05]
      assert transaction.value_date == ~D[2026-01-05]
      assert transaction.payee == "REWE"
      assert transaction.payer == nil
      assert transaction.iban == "DE89370400440532013000"
      assert transaction.purpose == "Wocheneinkauf\nKarte"
      assert transaction.transaction_type == "Kartenzahlung"
      assert transaction.customer_reference == "K-1"
      assert transaction.end_to_end_reference == "E2E-1"
      assert transaction.mandate_reference == "M-1"
      assert transaction.notes == "Notiz"
      assert Decimal.equal?(transaction.amount, Decimal.new("-42.50"))
    end

    test "converts Latin-1 exports to UTF-8", %{scope: scope} do
      row = String.replace(@hibiscus_row, "REWE", "Bäckerei")
      utf8 = csv([@hibiscus_header, row])
      latin1 = :unicode.characters_to_binary(utf8, :utf8, :latin1)

      assert %{imported: 1, errors: [], format: :hibiscus} =
               CsvImporter.import(latin1, user_id: scope.user.id)

      [transaction] = Transactions.list_transactions(scope)
      assert transaction.payee == "Bäckerei"
    end
  end

  test "rejects an unknown format", %{scope: scope} do
    assert %{imported: 0, errors: [{1, reason}], format: :unknown} =
             CsvImporter.import("foo;bar\n1;2\n", user_id: scope.user.id)

    assert reason =~ "unbekanntes CSV-Format"
  end
end
