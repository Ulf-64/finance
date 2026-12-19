defmodule Finance.Transactions.ImportFormatsTest do
  use Finance.DataCase, async: false

  alias Finance.Transactions
  alias Finance.Transactions.Import

  @qif """
  !Type:Bank
  D1/15/2026
  T-42.50
  PREWE
  MWocheneinkauf
  N123
  ^
  D1/16/2026
  T1500.00
  PArbeitgeber AG
  MGehalt Januar
  ^
  """

  @ofx """
  OFXHEADER:100
  DATA:OFXSGML

  <OFX>
  <BANKMSGSRSV1>
  <STMTTRNRS>
  <STMTRS>
  <CURDEF>EUR
  <BANKTRANLIST>
  <STMTTRN>
  <TRNTYPE>DEBIT
  <DTPOSTED>20260115
  <TRNAMT>-42.50
  <FITID>abc123
  <NAME>REWE
  <MEMO>Wocheneinkauf
  </STMTTRN>
  <STMTTRN>
  <TRNTYPE>CREDIT
  <DTPOSTED>20260116
  <TRNAMT>1500.00
  <FITID>def456
  <NAME>Arbeitgeber AG
  <MEMO>Gehalt
  </STMTTRN>
  </BANKTRANLIST>
  </STMTRS>
  </STMTTRNRS>
  </BANKMSGSRSV1>
  </OFX>
  """

  @mt940 """
  :20:STARTUMS
  :25:12030000/123456789
  :28C:1/1
  :60F:C260105EUR1000,00
  :61:2601050105D42,50NTRFNONREF//BANKREF1
  :86:?20Wocheneinkauf?21Karte?32REWE?33DKB
  :61:2601060106C1500,00NTRFNONREF//BANKREF2
  :86:?20Gehalt Januar?32Arbeitgeber AG
  :62F:C260106EUR2457,50
  """

  @camt """
  <?xml version="1.0" encoding="UTF-8"?>
  <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02">
    <BkToCstmrStmt>
      <Stmt>
        <Ntry>
          <Amt Ccy="EUR">42.50</Amt>
          <CdtDbtInd>DBIT</CdtDbtInd>
          <Sts>BOOK</Sts>
          <BookgDt><Dt>2026-01-15</Dt></BookgDt>
          <ValDt><Dt>2026-01-16</Dt></ValDt>
          <AcctSvcrRef>REF-1</AcctSvcrRef>
          <NtryDtls>
            <TxDtls>
              <Refs>
                <EndToEndId>E2E-1</EndToEndId>
                <MndtId>M-1</MndtId>
              </Refs>
              <RltdPties>
                <Dbtr><Nm>Max Mustermann</Nm></Dbtr>
                <DbtrAcct><Id><IBAN>DE00000000000000000000</IBAN></Id></DbtrAcct>
                <Cdtr><Nm>REWE</Nm></Cdtr>
                <CdtrAcct><Id><IBAN>DE89370400440532013000</IBAN></Id></CdtrAcct>
              </RltdPties>
              <RmtInf><Ustrd>Wocheneinkauf</Ustrd></RmtInf>
            </TxDtls>
          </NtryDtls>
        </Ntry>
        <Ntry>
          <Amt Ccy="EUR">1500.00</Amt>
          <CdtDbtInd>CRDT</CdtDbtInd>
          <Sts>BOOK</Sts>
          <BookgDt><Dt>2026-01-16</Dt></BookgDt>
          <ValDt><Dt>2026-01-16</Dt></ValDt>
          <AcctSvcrRef>REF-2</AcctSvcrRef>
          <NtryDtls>
            <TxDtls>
              <Refs><EndToEndId>E2E-2</EndToEndId></Refs>
              <RltdPties>
                <Dbtr><Nm>Arbeitgeber AG</Nm></Dbtr>
                <DbtrAcct><Id><IBAN>DE00000000000000000000</IBAN></Id></DbtrAcct>
              </RltdPties>
              <RmtInf><Ustrd>Gehalt Januar</Ustrd></RmtInf>
            </TxDtls>
          </NtryDtls>
        </Ntry>
      </Stmt>
    </BkToCstmrStmt>
  </Document>
  """

  test "imports QIF", %{scope: scope} do
    assert %{imported: 2, errors: [], format: :qif} =
             Import.import(@qif, "umsaetze.qif", user_id: scope.user.id)

    debit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Wocheneinkauf"))
    assert debit.booking_date == ~D[2026-01-15]
    assert debit.payee == "REWE"
    assert debit.customer_reference == "123"
    assert Decimal.equal?(debit.amount, Decimal.new("-42.50"))

    credit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Gehalt Januar"))
    assert credit.payer == "Arbeitgeber AG"
    assert Decimal.equal?(credit.amount, Decimal.new("1500.00"))
  end

  test "imports OFX/QFX", %{scope: scope} do
    assert %{imported: 2, errors: [], format: :ofx} =
             Import.import(@ofx, "umsaetze.ofx", user_id: scope.user.id)

    debit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Wocheneinkauf"))
    assert debit.booking_date == ~D[2026-01-15]
    assert debit.payee == "REWE"
    assert debit.currency == "EUR"
    assert debit.external_id == "abc123"
    assert Decimal.equal?(debit.amount, Decimal.new("-42.50"))

    credit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Gehalt"))
    assert credit.payer == "Arbeitgeber AG"
  end

  test "imports MT940", %{scope: scope} do
    assert %{imported: 2, errors: [], format: :mt940} =
             Import.import(@mt940, "umsaetze.sta", user_id: scope.user.id)

    debit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose =~ "Wocheneinkauf"))
    assert debit.booking_date == ~D[2026-01-05]
    assert debit.value_date == ~D[2026-01-05]
    assert debit.payee == "REWE DKB"
    assert debit.currency == "EUR"
    assert debit.customer_reference == "BANKREF1"
    assert Decimal.equal?(debit.amount, Decimal.new("-42.50"))

    credit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose =~ "Gehalt Januar"))
    assert credit.payer == "Arbeitgeber AG"
    assert Decimal.equal?(credit.amount, Decimal.new("1500.00"))
  end

  test "imports the foreign-currency side from MT940 field 86", %{scope: scope} do
    mt940 = """
    :20:STARTUMS
    :25:12030000/123456789
    :28C:1/1
    :60F:C260105EUR1000,00
    :61:2601050105D50,00NTRFNONREF//BANKREF9
    :86:?20Einkauf OCMT/USD54,06/EXCH/1,0812/?32REWE
    :62F:C260106EUR950,00
    """

    assert %{imported: 1, errors: []} =
             Import.import(mt940, "umsaetze.sta", user_id: scope.user.id)

    [debit] = Transactions.list_transactions(scope)
    assert Decimal.equal?(debit.amount, Decimal.new("-50.00"))
    assert Decimal.equal?(debit.original_amount, Decimal.new("54.06"))
    assert debit.original_currency == "USD"
    assert Decimal.equal?(debit.exchange_rate, Decimal.new("1.0812"))
    assert debit.payee == "REWE"
    assert debit.purpose == "Einkauf, Originalbetrag: 54,06 USD, Wechselkurs: 1,0812"
  end

  test "imports camt.053", %{scope: scope} do
    assert %{imported: 2, errors: [], format: :camt} =
             Import.import(@camt, "umsaetze.xml", user_id: scope.user.id)

    debit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Wocheneinkauf"))
    assert debit.booking_date == ~D[2026-01-15]
    assert debit.value_date == ~D[2026-01-16]
    assert debit.payee == "REWE"
    assert debit.iban == "DE89370400440532013000"
    assert debit.currency == "EUR"
    assert debit.end_to_end_reference == "E2E-1"
    assert debit.mandate_reference == "M-1"
    assert Decimal.equal?(debit.amount, Decimal.new("-42.50"))

    credit = Enum.find(Transactions.list_transactions(scope), &(&1.purpose == "Gehalt Januar"))
    assert credit.payer == "Arbeitgeber AG"
    assert Decimal.equal?(credit.amount, Decimal.new("1500.00"))
  end

  test "importing the same camt file twice without an account skips known bookings", %{
    scope: scope
  } do
    assert %{imported: 2} = Import.import(@camt, "umsaetze.xml", user_id: scope.user.id)

    assert %{imported: 0, skipped: 2} =
             Import.import(@camt, "umsaetze.xml", user_id: scope.user.id)

    assert length(Transactions.list_transactions(scope)) == 2
  end

  test "importing the same camt file twice into an account skips known bookings", %{
    scope: scope
  } do
    {:ok, account} = Finance.Accounts.create_account(scope, %{"name" => "Giro"})
    opts = [user_id: scope.user.id, account_id: account.id]

    assert %{imported: 2} = Import.import(@camt, "umsaetze.xml", opts)
    assert %{imported: 0, skipped: 2} = Import.import(@camt, "umsaetze.xml", opts)
  end

  test "dispatches CSV files to the CSV importer", %{scope: scope} do
    csv = """
    Buchungsdatum;Wertstellung;Status;Zahlungspflichtige*r;Zahlungsempfänger*in;Verwendungszweck;Umsatztyp;IBAN;Betrag (€);Gläubiger-ID;Mandatsreferenz;Kundenreferenz
    15.01.2026;15.01.2026;Gebucht;;REWE;Wocheneinkauf;Kartenzahlung;DE89370400440532013000;-42,50;;;
    """

    assert %{imported: 1, errors: [], format: :dkb} =
             Import.import(csv, "umsaetze.csv", user_id: scope.user.id)
  end

  test "assigns imported rows to the user's own target account", %{scope: scope} do
    {:ok, account} = Finance.Accounts.create_account(scope, %{"name" => "Giro"})

    assert %{imported: 2} =
             Import.import(@qif, "umsaetze.qif", user_id: scope.user.id, account_id: account.id)

    assert Enum.all?(Transactions.list_transactions(scope), &(&1.account_id == account.id))
  end

  test "never writes rows into another user's account", %{scope: scope} do
    other_scope = Finance.AccountsFixtures.user_scope_fixture()
    {:ok, foreign} = Finance.Accounts.create_account(other_scope, %{"name" => "Fremd"})

    assert %{imported: 2} =
             Import.import(@qif, "umsaetze.qif", user_id: scope.user.id, account_id: foreign.id)

    refute Repo.exists?(from t in Finance.Transaction, where: t.account_id == ^foreign.id)
    assert Enum.all?(Transactions.list_transactions(scope), &is_nil(&1.account_id))
  end

  test "reports empty QIF files", %{scope: scope} do
    assert %{imported: 0, errors: [{1, reason}], format: :qif} =
             Import.import("!Type:Bank\n", "leer.qif", user_id: scope.user.id)

    assert reason =~ "keine QIF-Umsätze"
  end
end
