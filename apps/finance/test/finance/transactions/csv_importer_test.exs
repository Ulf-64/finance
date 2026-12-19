defmodule Finance.Transactions.CsvImporterTest do
  use Finance.DataCase, async: false

  alias Finance.Transactions
  alias Finance.Transactions.CsvImporter

  @header "Buchungsdatum;Wertstellung;Status;Zahlungspflichtige*r;Zahlungsempfänger*in;Verwendungszweck;Umsatztyp;IBAN;Betrag (€);Gläubiger-ID;Mandatsreferenz;Kundenreferenz"

  defp csv(rows) when is_list(rows), do: Enum.join([@header | rows], "\n")

  describe "import/1" do
    test "imports a valid row", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;16.01.2026;Gebucht;Max Mustermann;Stadtwerke;Stromrechnung;Lastschrift;DE89370400440532013000;-42,50;DE98ZZZ09999999999;M-12345;K-67890"
        ])

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)

      [transaction] = Transactions.list_transactions(scope)
      assert transaction.booking_date == ~D[2026-01-15]
      assert transaction.value_date == ~D[2026-01-16]
      assert transaction.status == "Gebucht"
      assert transaction.payer == "Max Mustermann"
      assert transaction.payee == "Stadtwerke"
      assert transaction.purpose == "Stromrechnung"
      assert transaction.transaction_type == "Lastschrift"
      assert transaction.iban == "DE89370400440532013000"
      assert Decimal.equal?(transaction.amount, Decimal.new("-42.50"))
      assert transaction.creditor_id == "DE98ZZZ09999999999"
      assert transaction.mandate_reference == "M-12345"
      assert transaction.customer_reference == "K-67890"
    end

    test "imports the foreign-currency columns", %{scope: scope} do
      header =
        @header <>
          ";Originalbetrag;Originalbetrag Währung;Umrechnungskurs;Gebühren;Gebühren Währung"

      csv =
        Enum.join(
          [
            header,
            "15.01.2026;16.01.2026;Gebucht;;Hotel;Nacht;;DE89;-450,00;;;;50,00;USD;1,0812;2,50;EUR"
          ],
          "\n"
        )

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)

      [transaction] = Transactions.list_transactions(scope)
      assert Decimal.equal?(transaction.amount, Decimal.new("-450.00"))
      assert Decimal.equal?(transaction.original_amount, Decimal.new("50.00"))
      assert transaction.original_currency == "USD"
      assert Decimal.equal?(transaction.exchange_rate, Decimal.new("1.0812"))
      assert Decimal.equal?(transaction.charges, Decimal.new("2.50"))
      assert transaction.charges_currency == "EUR"
    end

    test "defaults the currency to the target account", %{scope: scope} do
      {:ok, account} =
        Finance.Accounts.create_account(scope, %{
          "name" => "Dollar",
          "currency" => "USD",
          "balance" => "0"
        })

      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-10,00;;;"
        ])

      assert %{imported: 1, errors: []} =
               CsvImporter.import(csv, user_id: scope.user.id, account_id: account.id)

      [transaction] = Transactions.list_transactions(scope)
      assert transaction.currency == "USD"
    end

    test "expands two-digit years (DKB short form) to 2000+", %{scope: scope} do
      csv =
        csv([
          "30.04.26;30.04.26;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-10,00;;;"
        ])

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)
      [t] = Transactions.list_transactions(scope)
      assert t.booking_date == ~D[2026-04-30]
      assert t.value_date == ~D[2026-04-30]
    end

    test "parses German thousand separators in amounts", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;Arbeitgeber AG;Gehalt;Gutschrift;DE89370400440532013000;2.500,00;;;"
        ])

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)
      [t] = Transactions.list_transactions(scope)
      assert Decimal.equal?(t.amount, Decimal.new("2500.00"))
    end

    test "converts empty optional fields to nil", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Stromrechnung;;DE89370400440532013000;-42,50;;;"
        ])

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)
      [t] = Transactions.list_transactions(scope)
      assert t.payer == nil
      assert t.transaction_type == nil
      assert t.creditor_id == nil
      assert t.mandate_reference == nil
      assert t.customer_reference == nil
    end

    test "imports valid rows and reports invalid ones with line numbers", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-10,00;;;",
          "kaputt;15.01.2026;Gebucht;;X;Y;Z;DE89;-1,00;;;",
          "16.01.2026;16.01.2026;Gebucht;;Supermarkt;Einkauf;Lastschrift;DE89;-23,99;;;"
        ])

      assert %{imported: 2, errors: [{3, reason}]} =
               CsvImporter.import(csv, user_id: scope.user.id)

      assert reason =~ "ungültiges Datum"
    end

    test "reports invalid amount", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;X;Y;Z;DE89;not-a-number;;;"
        ])

      assert %{imported: 0, errors: [{2, reason}]} =
               CsvImporter.import(csv, user_id: scope.user.id)

      assert reason =~ "ungültiger Betrag"
    end

    test "reports changeset errors with line number", %{scope: scope} do
      csv =
        csv([
          ";15.01.2026;Gebucht;;X;Y;Z;DE89;-1,00;;;"
        ])

      assert %{imported: 0, errors: [{2, reason}]} =
               CsvImporter.import(csv, user_id: scope.user.id)

      assert reason =~ "booking_date"
    end

    test "returns empty result for header-only input", %{scope: scope} do
      assert %{imported: 0, errors: []} =
               CsvImporter.import(@header <> "\n", user_id: scope.user.id)
    end

    test "imports transactions without a group — classification is decoupled", %{scope: scope} do
      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Stromrechnung;Lastschrift;DE89;-42,50;;;",
          "16.01.2026;16.01.2026;Gebucht;;Supermarkt;Einkauf;Lastschrift;DE89;-23,99;;;"
        ])

      assert %{imported: 2, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)
      transactions = Transactions.list_transactions(scope)
      assert Enum.all?(transactions, &is_nil(&1.group_id))
      assert Transactions.list_groups(scope) == []
    end

    test "broadcasts {:transactions_imported, n} on success", %{scope: scope} do
      Transactions.subscribe(scope)

      csv = csv(["15.01.2026;15.01.2026;Gebucht;;X;Y;Lastschrift;DE89;-1,00;;;"])

      assert %{imported: 1} = CsvImporter.import(csv, user_id: scope.user.id)
      assert_receive {:transactions_imported, 1}
    end

    test "skips DKB-style preamble + BOM and parses quoted fields", %{scope: scope} do
      csv = """
      ﻿"Girokonto";"DE92120300001234567044"
      "Zeitraum:";"01.04.2026 - 30.04.2026"
      "Kontostand vom 17.05.2026:";"2.101,39 €"

      "Buchungsdatum";"Wertstellung";"Status";"Zahlungspflichtige*r";"Zahlungsempfänger*in";"Verwendungszweck";"Umsatztyp";"IBAN";"Betrag (€)";"Gläubiger-ID";"Mandatsreferenz";"Kundenreferenz"
      "15.04.2026";"15.04.2026";"Gebucht";"";"Stadtwerke";"Stromrechnung";"Lastschrift";"DE89370400440532013000";"-42,50";"";"";""
      """

      assert %{imported: 1, errors: []} = CsvImporter.import(csv, user_id: scope.user.id)
      [t] = Transactions.list_transactions(scope)
      assert t.payee == "Stadtwerke"
      assert Decimal.equal?(t.amount, Decimal.new("-42.50"))
    end

    test "error line numbers refer to absolute file lines when preamble is present", %{
      scope: scope
    } do
      csv = """
      ﻿"Girokonto";"DE74"
      "Zeitraum:";"…"

      Buchungsdatum;Wertstellung;Status;Zahlungspflichtige*r;Zahlungsempfänger*in;Verwendungszweck;Umsatztyp;IBAN;Betrag (€);Gläubiger-ID;Mandatsreferenz;Kundenreferenz
      kaputt;15.01.2026;Gebucht;;X;Y;Z;DE89;-1,00;;;
      """

      assert %{imported: 0, errors: [{5, reason}]} =
               CsvImporter.import(csv, user_id: scope.user.id)

      assert reason =~ "ungültiges Datum"
    end
  end

  describe "account assignment" do
    alias Finance.Accounts

    @row "15.01.2026;16.01.2026;Gebucht;Max Mustermann;Stadtwerke;Strom;Lastschrift;DE89370400440532013000;-42,50;;;"

    test "explicit :account_id option attaches every imported row to that account", %{
      scope: scope
    } do
      {:ok, account} =
        Accounts.create_account(scope, %{
          name: "Test",
          iban: "DE99100000000000000099"
        })

      csv = csv([@row])

      assert %{imported: 1} =
               CsvImporter.import(csv, user_id: scope.user.id, account_id: account.id)

      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == account.id
    end

    test "without opts, transactions get no account", %{scope: scope} do
      assert %{imported: 1} = CsvImporter.import(csv([@row]), user_id: scope.user.id)
      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == nil
    end

    test "auto-resolves account from DKB preamble IBAN when no opt given", %{scope: scope} do
      # DKB-style preamble: the actual account IBAN sits after "Kontonummer:".
      # If an account with that IBAN already exists, the import assigns to it.
      {:ok, account} =
        Accounts.create_account(scope, %{
          name: "Hauptkonto",
          iban: "DE16200411110123456703"
        })

      preamble = """
      "Konto";"Girokonto"
      "Kontonummer:";"DE16 2004 1111 0123 4567 03 / Hauptkonto"
      "Zeitraum:";"vom: 01.01.2026 bis: 31.01.2026"

      """

      csv = preamble <> csv([@row])
      assert %{imported: 1} = CsvImporter.import(csv, user_id: scope.user.id)

      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == account.id
    end

    test "explicit option still overrides a preamble IBAN match", %{scope: scope} do
      {:ok, preamble_account} =
        Accounts.create_account(scope, %{name: "From preamble", iban: "DE16200411110123456703"})

      {:ok, override_account} =
        Accounts.create_account(scope, %{name: "Override", iban: "DE99100000000000000099"})

      preamble = """
      "Kontonummer:";"DE16 2004 1111 0123 4567 03"

      """

      csv = preamble <> csv([@row])

      assert %{imported: 1} =
               CsvImporter.import(csv, user_id: scope.user.id, account_id: override_account.id)

      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == override_account.id
      refute tx.account_id == preamble_account.id
    end

    test "transfer to another own account only books on the import account", %{scope: scope} do
      # No mirror booking on the target account: it gets its own booking from
      # its own import or bank sync.
      {:ok, giro} =
        Accounts.create_account(scope, %{name: "Giro", iban: "DE16200411110123456703"})

      {:ok, spar} =
        Accounts.create_account(scope, %{name: "Sparkonto", iban: "DE89370400440532013000"})

      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;Jonas;Jonas;Sparen;Überweisung;DE89370400440532013000;-200,00;;;"
        ])

      assert %{imported: 1} = CsvImporter.import(csv, user_id: scope.user.id, account_id: giro.id)

      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == giro.id
      assert Decimal.equal?(tx.amount, Decimal.new("-200.00"))
      assert tx.iban == spar.iban
    end

    test "importing both sides of an own transfer books each side once", %{scope: scope} do
      {:ok, giro} =
        Accounts.create_account(scope, %{name: "Giro", iban: "DE16200411110123456703"})

      {:ok, spar} =
        Accounts.create_account(scope, %{name: "Sparkonto", iban: "DE89370400440532013000"})

      giro_csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;Jonas;Jonas;Sparen;Überweisung;DE89370400440532013000;-200,00;;;"
        ])

      # The Sparkonto's own export shows the inflow with a different value date,
      # as is common between banks.
      spar_csv =
        csv([
          "15.01.2026;16.01.2026;Gebucht;Jonas;Jonas;Sparen;Überweisung;DE16200411110123456703;200,00;;;"
        ])

      assert %{imported: 1} =
               CsvImporter.import(giro_csv, user_id: scope.user.id, account_id: giro.id)

      assert %{imported: 1} =
               CsvImporter.import(spar_csv, user_id: scope.user.id, account_id: spar.id)

      accounts = Accounts.list_accounts(scope) |> Enum.sort_by(& &1.name)
      [giro_state, spar_state] = accounts

      assert Decimal.equal?(giro_state.current_balance, Decimal.new("-200.00"))
      assert Decimal.equal?(spar_state.current_balance, Decimal.new("200.00"))
    end

    test "row whose counterparty IBAN matches the import target itself stays on target", %{
      scope: scope
    } do
      # Edge case: a row's iban is somehow the same as the importing account.
      # Routing logic would still pick the same id, so effective result equals
      # the default.
      {:ok, giro} =
        Accounts.create_account(scope, %{name: "Giro", iban: "DE16200411110123456703"})

      csv =
        csv([
          "15.01.2026;15.01.2026;Gebucht;Self;Self;X;Eigen;DE16200411110123456703;-10,00;;;"
        ])

      assert %{imported: 1} = CsvImporter.import(csv, user_id: scope.user.id, account_id: giro.id)
      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == giro.id
    end

    test "preamble IBAN that doesn't match any account leaves account_id nil", %{scope: scope} do
      preamble = """
      "Kontonummer:";"DE99999999999999999999"

      """

      csv = preamble <> csv([@row])
      assert %{imported: 1} = CsvImporter.import(csv, user_id: scope.user.id)

      [tx] = Transactions.list_transactions(scope)
      assert tx.account_id == nil
    end
  end

  describe "deduplication" do
    @row "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Stromrechnung;Lastschrift;DE89;-42,50;;;"

    test "re-importing the same row skips the duplicate", %{scope: scope} do
      first = CsvImporter.import(csv([@row]), user_id: scope.user.id)
      assert %{imported: 1, skipped: 0, errors: []} = first

      second = CsvImporter.import(csv([@row]), user_id: scope.user.id)
      assert %{imported: 0, skipped: 1, errors: []} = second

      assert length(Transactions.list_transactions(scope)) == 1
    end

    test "duplicates within a single import are skipped, distinct rows kept", %{scope: scope} do
      result = CsvImporter.import(csv([@row, @row, @row]), user_id: scope.user.id)
      assert %{imported: 1, skipped: 2, errors: []} = result
      assert length(Transactions.list_transactions(scope)) == 1
    end

    test "differs by amount → not a duplicate", %{scope: scope} do
      a = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-42,50;;;"
      b = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-50,00;;;"

      assert %{imported: 2, skipped: 0, errors: []} =
               CsvImporter.import(csv([a, b]), user_id: scope.user.id)
    end

    test "differs by purpose → not a duplicate", %{scope: scope} do
      a = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom Januar;Lastschrift;DE89;-42,50;;;"
      b = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom Februar;Lastschrift;DE89;-42,50;;;"

      assert %{imported: 2, skipped: 0, errors: []} =
               CsvImporter.import(csv([a, b]), user_id: scope.user.id)
    end

    test "same booking in different currencies is not a duplicate", %{scope: scope} do
      header = @header <> ";Währung"
      a = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-42,50;;;;"
      b = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89;-42,50;;;;USD"

      assert %{imported: 2, skipped: 0, errors: []} =
               CsvImporter.import(Enum.join([header, a, b], "\n"), user_id: scope.user.id)

      assert Transactions.list_transactions(scope)
             |> Enum.map(& &1.currency)
             |> Enum.sort_by(&(&1 || "")) == [nil, "USD"]
    end

    test "rows with NULL payer/purpose still deduplicate (NULLS NOT DISTINCT)", %{scope: scope} do
      # Same booking_date + value_date + amount + payee, payer/purpose blank.
      # Without NULLS NOT DISTINCT, the two NULL rows would not collide.
      row = "15.01.2026;15.01.2026;Gebucht;;Stadtwerke;;Lastschrift;DE89;-10,00;;;"

      first = CsvImporter.import(csv([row]), user_id: scope.user.id)
      assert %{imported: 1, skipped: 0} = first

      second = CsvImporter.import(csv([row]), user_id: scope.user.id)
      assert %{imported: 0, skipped: 1} = second
    end

    test "broadcast fires for imported count only, not for skipped duplicates", %{scope: scope} do
      Transactions.subscribe(scope)
      CsvImporter.import(csv([@row]), user_id: scope.user.id)
      assert_receive {:transactions_imported, 1}

      CsvImporter.import(csv([@row]), user_id: scope.user.id)
      refute_receive {:transactions_imported, _}, 100
    end
  end
end
