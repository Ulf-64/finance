defmodule Finance.Transactions.PaypalImporterTest do
  use Finance.DataCase, async: false

  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions.Import

  # Header of PayPal's German activity download ("Alle Transaktionen", CSV).
  @columns [
    "Datum",
    "Uhrzeit",
    "Zeitzone",
    "Name",
    "Typ",
    "Status",
    "Währung",
    "Brutto",
    "Gebühr",
    "Netto",
    "Absender E-Mail-Adresse",
    "Empfänger E-Mail-Adresse",
    "Transaktionscode",
    "Lieferadresse",
    "Adress-Status",
    "Artikelbezeichnung",
    "Artikelnummer",
    "Versand- und Bearbeitungsgebühr",
    "Versicherungsbetrag",
    "Umsatzsteuer",
    "Option 1 Name",
    "Option 1 Wert",
    "Option 2 Name",
    "Option 2 Wert",
    "Zugehöriger Transaktionscode",
    "Rechnungsnummer",
    "Zollnummer",
    "Anzahl",
    "Empfangsnummer",
    "Guthaben",
    "Adresszeile 1",
    "Adresszusatz",
    "Ort",
    "Bundesland",
    "PLZ",
    "Land",
    "Telefon",
    "Betreff",
    "Hinweis",
    "Ländervorwahl",
    "Auswirkung auf Guthaben"
  ]

  # Anonymized copy of a real export: a purchase funded by direct debit, an
  # incoming payment that stays on the balance, and a purchase paid partly
  # from that balance and partly by direct debit.
  @rows [
    %{
      "Datum" => "04.01.2026",
      "Name" => "Streaming GmbH",
      "Typ" => "Zahlung im Einzugsverfahren mit Zahlungsrechnung",
      "Status" => "Abgeschlossen",
      "Brutto" => "-6,99",
      "Netto" => "-6,99",
      "Transaktionscode" => "1AA11111AA1111111",
      "Artikelbezeichnung" => "Abo Januar",
      "Betreff" => "Abo Januar",
      "Zugehöriger Transaktionscode" => "B-11111111111111111",
      "Rechnungsnummer" => "INV-1",
      "Guthaben" => "-6,99",
      "Auswirkung auf Guthaben" => "Soll"
    },
    %{
      "Datum" => "04.01.2026",
      "Typ" => "Bankgutschrift auf PayPal-Konto ",
      "Status" => "Ausstehend",
      "Brutto" => "6,99",
      "Netto" => "6,99",
      "Transaktionscode" => "2BB22222BB2222222",
      "Artikelbezeichnung" => "Abo Januar",
      "Betreff" => "Abo Januar",
      "Zugehöriger Transaktionscode" => "1AA11111AA1111111",
      "Rechnungsnummer" => "INV-1",
      "Guthaben" => "0,00",
      "Auswirkung auf Guthaben" => "Haben"
    },
    %{
      "Datum" => "05.06.2026",
      "Name" => "Erika Musterfrau",
      "Typ" => "Handyzahlung",
      "Status" => "Abgeschlossen",
      "Brutto" => "12,00",
      "Netto" => "12,00",
      "Transaktionscode" => "3CC33333CC3333333",
      "Guthaben" => "12,00",
      "Auswirkung auf Guthaben" => "Haben"
    },
    %{
      "Datum" => "20.09.2026",
      "Name" => "Shop AG",
      "Typ" => "Zahlung im Einzugsverfahren mit Zahlungsrechnung",
      "Status" => "Abgeschlossen",
      "Brutto" => "-42,69",
      "Netto" => "-42,69",
      "Transaktionscode" => "4DD44444DD4444444",
      "Artikelbezeichnung" => "Bestellung 4711",
      "Betreff" => "Bestellung 4711",
      "Guthaben" => "-30,69",
      "Auswirkung auf Guthaben" => "Soll"
    },
    %{
      "Datum" => "20.09.2026",
      "Typ" => "Bankgutschrift auf PayPal-Konto ",
      "Status" => "Ausstehend",
      "Brutto" => "30,69",
      "Netto" => "30,69",
      "Transaktionscode" => "5EE55555EE5555555",
      "Artikelbezeichnung" => "Bestellung 4711",
      "Betreff" => "Bestellung 4711",
      "Zugehöriger Transaktionscode" => "4DD44444DD4444444",
      "Guthaben" => "0,00",
      "Auswirkung auf Guthaben" => "Haben"
    }
  ]

  defp csv(rows) do
    lines =
      Enum.map([Map.new(@columns, &{&1, &1}) | rows], fn row ->
        Enum.map_join(@columns, ",", fn column ->
          defaults = %{"Uhrzeit" => "09:30:00", "Zeitzone" => "Europe/Berlin", "Währung" => "EUR"}
          value = Map.get(row, column, Map.get(defaults, column, ""))
          ~s("#{value}")
        end)
      end)

    # PayPal prefixes the file with a UTF-8 BOM.
    "﻿" <> Enum.join(lines, "\r\n")
  end

  defp import(scope, account, rows) do
    Import.import(csv(rows), "Download.CSV", user_id: scope.user.id, account_id: account.id)
  end

  defp transactions(account) do
    Repo.all(from t in Transaction, where: t.account_id == ^account.id, order_by: t.id)
  end

  setup %{scope: scope} do
    {:ok, account} =
      Finance.Accounts.create_account(scope, %{
        "name" => "PayPal",
        "type" => "PayPal",
        "balance" => "0"
      })

    %{account: account}
  end

  test "imports every row that changes the balance", %{scope: scope, account: account} do
    assert %{imported: 5, skipped: 0, errors: []} = import(scope, account, @rows)

    # The balance ends at 0 like PayPal's running "Guthaben" column.
    total = account |> transactions() |> Enum.map(& &1.amount) |> Enum.reduce(&Decimal.add/2)
    assert Decimal.equal?(total, 0)
  end

  test "maps a payment to the merchant", %{scope: scope, account: account} do
    import(scope, account, @rows)

    [payment | _] = transactions(account)
    assert payment.booking_date == ~D[2026-01-04]
    assert Decimal.equal?(payment.amount, Decimal.new("-6.99"))
    assert payment.currency == "EUR"
    assert payment.payee == "Streaming GmbH"
    assert payment.payer == nil
    assert payment.status == "Abgeschlossen"
    assert payment.transaction_type == "Zahlung im Einzugsverfahren mit Zahlungsrechnung"
    assert payment.purpose == "Abo Januar\nTransaktionscode 1AA11111AA1111111"
    assert payment.customer_reference == "INV-1"
    assert payment.external_id == "1AA11111AA1111111"
  end

  test "keeps the direct-debit funding row", %{scope: scope, account: account} do
    import(scope, account, @rows)

    funding = account |> transactions() |> Enum.at(1)
    assert Decimal.equal?(funding.amount, Decimal.new("6.99"))
    assert funding.transaction_type == "Bankgutschrift auf PayPal-Konto"
    assert funding.status == "Ausstehend"
    assert funding.payer == nil
  end

  test "assigns an incoming payment to the sender", %{scope: scope, account: account} do
    import(scope, account, @rows)

    incoming = account |> transactions() |> Enum.at(2)
    assert incoming.payer == "Erika Musterfrau"
    assert incoming.payee == nil
    assert incoming.purpose == "Transaktionscode 3CC33333CC3333333"
  end

  test "keeps two identical purchases on the same day apart", %{scope: scope, account: account} do
    [payment | _] = @rows
    twin = %{payment | "Transaktionscode" => "6FF66666FF6666666"}

    assert %{imported: 2} = import(scope, account, [payment, twin])
  end

  test "skips rows that do not affect the balance", %{scope: scope, account: account} do
    memo = %{hd(@rows) | "Auswirkung auf Guthaben" => "Memo", "Transaktionscode" => "7GG7"}

    assert %{imported: 1, errors: []} = import(scope, account, [memo, Enum.at(@rows, 2)])
  end

  test "skips everything on a repeated import", %{scope: scope, account: account} do
    import(scope, account, @rows)

    assert %{imported: 0, skipped: 5, errors: []} = import(scope, account, @rows)
  end

  test "reports a row with an invalid amount", %{scope: scope, account: account} do
    broken = %{hd(@rows) | "Netto" => "abc"}

    assert %{imported: 0, errors: [{2, _reason}]} = import(scope, account, [broken])
  end
end
