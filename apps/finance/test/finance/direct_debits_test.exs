defmodule Finance.DirectDebitsTest do
  use Finance.DataCase, async: false

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.DirectDebits
  alias Finance.DirectDebits.Collection
  alias Finance.Exports.Pain008
  alias Finance.Repo

  @creditor_iban "DE89370400440532013000"
  @creditor_id "DE98ZZZ09999999999"

  setup %{scope: scope} do
    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Vermietung",
        "iban" => @creditor_iban,
        "balance" => "0"
      })

    %{account: account}
  end

  defp mandate_attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "creditor_id" => @creditor_id,
        "mandate_reference" => "M-2024-001",
        "debtor_name" => "Max Mustermann",
        "debtor_iban" => "DE02120300000000202051",
        "mandate_date" => "2024-01-15",
        "sequence_type" => "RCUR",
        "local_instrument" => "CORE"
      },
      overrides
    )
  end

  defp collection_attrs(account, mandate, overrides \\ %{}) do
    Map.merge(
      %{
        "account_id" => to_string(account.id),
        "mandate_id" => to_string(mandate.id),
        "amount" => "120.50",
        "collection_date" => "2026-11-15",
        "remittance" => "Miete November",
        "sequence_type" => "RCUR"
      },
      overrides
    )
  end

  describe "mandates" do
    test "normalizes IBAN and applies SEPA defaults", %{scope: scope} do
      assert {:ok, mandate} =
               DirectDebits.create_mandate(
                 scope,
                 mandate_attrs(%{"debtor_iban" => "de02 1203 0000 0000 2020 51"})
               )

      assert mandate.debtor_iban == "DE02120300000000202051"
      assert mandate.sequence_type == "RCUR"
      assert mandate.local_instrument == "CORE"
      assert mandate.active
    end

    test "rejects a second mandate with the same creditor and reference", %{scope: scope} do
      assert {:ok, _mandate} = DirectDebits.create_mandate(scope, mandate_attrs())

      assert {:error, changeset} = DirectDebits.create_mandate(scope, mandate_attrs())
      assert %{mandate_reference: ["ist bereits gespeichert"]} = errors_on(changeset)
    end

    test "refuses foreign mandates", %{scope: scope} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())
      other = Scope.for_user(Finance.AccountsFixtures.user_fixture())

      assert_raise Ecto.NoResultsError, fn -> DirectDebits.get_mandate!(other, mandate.id) end
    end
  end

  describe "collections" do
    test "copies the mandate onto the collection", %{scope: scope, account: account} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())

      assert {:ok, %Collection{} = collection} =
               DirectDebits.create_collection(scope, collection_attrs(account, mandate))

      assert collection.status == "draft"
      assert collection.creditor_id == @creditor_id
      assert collection.mandate_reference == "M-2024-001"
      assert collection.mandate_date == ~D[2024-01-15]
      assert collection.debtor_name == "Max Mustermann"
      assert collection.debtor_iban == "DE02120300000000202051"
      assert collection.account_id == account.id
      assert Decimal.equal?(collection.amount, Decimal.new("120.50"))
    end

    test "takes the sequence type from the mandate", %{scope: scope, account: account} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())

      assert {:ok, collection} =
               DirectDebits.create_collection(
                 scope,
                 collection_attrs(account, mandate, %{"sequence_type" => "OOFF"})
               )

      assert collection.sequence_type == "RCUR"

      {:ok, _mandate} = DirectDebits.update_mandate(scope, mandate, %{"sequence_type" => "FNAL"})

      assert {:ok, collection} =
               DirectDebits.update_collection(
                 scope,
                 collection,
                 collection_attrs(account, mandate, %{"sequence_type" => "FRST"})
               )

      assert collection.sequence_type == "FNAL"
    end

    test "refuses an inactive mandate", %{scope: scope, account: account} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs(%{"active" => false}))

      assert {:error, :mandate_inactive} =
               DirectDebits.create_collection(scope, collection_attrs(account, mandate))
    end

    test "refuses another user's mandate", %{scope: scope} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())
      other = Scope.for_user(Finance.AccountsFixtures.user_fixture())

      {:ok, other_account} =
        Accounts.create_account(other, %{"name" => "Fremd", "iban" => "DE02120300000000202051"})

      assert {:error, :mandate_not_found} =
               DirectDebits.create_collection(other, collection_attrs(other_account, mandate))
    end

    test "locks exported collections", %{scope: scope, account: account} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())

      {:ok, collection} =
        DirectDebits.create_collection(scope, collection_attrs(account, mandate))

      assert DirectDebits.mark_exported(scope, [collection]) == 1
      assert Repo.get!(Collection, collection.id).status == "exported"

      assert {:error, :not_a_draft} =
               DirectDebits.update_collection(
                 scope,
                 collection,
                 collection_attrs(account, mandate, %{"amount" => "99.00"})
               )
    end
  end

  describe "pain.008 import" do
    test "creates mandates and draft collections", %{scope: scope, account: account} do
      assert %{imported: 2, skipped: 0, mandates: 2, errors: []} =
               DirectDebits.import_pain008(
                 scope,
                 pain008(@creditor_iban, [
                   {"M-2024-001", "DE02120300000000202051", "Max Mustermann", "120.50", "E2E-1"},
                   {"M-2024-002", "DE02120300000000202052", "Erika Musterfrau", "80.00", "E2E-2"}
                 ])
               )

      assert [first_mandate, second_mandate] =
               scope |> DirectDebits.list_mandates() |> Enum.sort_by(& &1.mandate_reference)

      assert first_mandate.creditor_id == @creditor_id
      assert first_mandate.mandate_date == ~D[2024-01-15]
      assert first_mandate.local_instrument == "CORE"
      assert second_mandate.mandate_reference == "M-2024-002"

      assert [first, second] = DirectDebits.list_draft_collections(scope)
      assert first.collection_date == ~D[2026-11-15]
      assert first.account_id == account.id
      assert first.remittance == "Miete November"
      assert second.debtor_name == "Erika Musterfrau"
      assert second.end_to_end_id == "E2E-2"
    end

    test "skips debits that are already stored", %{scope: scope} do
      xml =
        pain008(@creditor_iban, [
          {"M-2024-001", "DE02120300000000202051", "Max", "120.50", "E2E-1"}
        ])

      assert %{imported: 1, skipped: 0} = DirectDebits.import_pain008(scope, xml)
      assert %{imported: 0, skipped: 1} = DirectDebits.import_pain008(scope, xml)
      assert length(DirectDebits.list_draft_collections(scope)) == 1
    end

    test "reports a missing creditor account", %{scope: scope} do
      xml =
        pain008("DE00000000000000000000", [
          {"M-2024-001", "DE02120300000000202051", "Max", "120.50", "E2E-1"}
        ])

      assert %{imported: 0, errors: [{1, message}]} = DirectDebits.import_pain008(scope, xml)
      assert message =~ "kein passendes Konto"
      assert DirectDebits.list_draft_collections(scope) == []
    end

    test "falls back to the given account", %{scope: scope, account: account} do
      xml =
        pain008("DE00000000000000000000", [
          {"M-2024-001", "DE02120300000000202051", "Max", "120.50", "E2E-1"}
        ])

      assert %{imported: 1, errors: []} =
               DirectDebits.import_pain008(scope, xml, account_id: account.id)
    end

    test "reports a file without direct debits", %{scope: scope} do
      assert %{imported: 0, errors: [{1, message}]} =
               DirectDebits.import_pain008(scope, "<Document></Document>")

      assert message =~ "keine pain.008"
    end
  end

  describe "pain.008 export" do
    test "groups collections and writes the mandate data", %{scope: scope, account: account} do
      {:ok, mandate} = DirectDebits.create_mandate(scope, mandate_attrs())
      {:ok, _} = DirectDebits.create_collection(scope, collection_attrs(account, mandate))

      collections = DirectDebits.list_draft_collections(scope)
      assert {:ok, xml} = Pain008.export(collections)

      assert xml =~ "<PmtMtd>DD</PmtMtd>"
      assert xml =~ "<ReqdColltnDt>2026-11-15</ReqdColltnDt>"
      assert xml =~ "<IBAN>#{@creditor_iban}</IBAN>"
      assert xml =~ "<MndtId>M-2024-001</MndtId>"
      assert xml =~ "<DtOfSgntr>2024-01-15</DtOfSgntr>"
      assert xml =~ ~s(<InstdAmt Ccy="EUR">120.50</InstdAmt>)
      assert xml =~ "<Nm>Max Mustermann</Nm>"
      assert xml =~ "<Id>#{@creditor_id}</Id>"
    end

    test "refuses an empty outbox" do
      assert Pain008.export([]) == {:error, :no_collections}
    end
  end

  defp pain008(creditor_iban, entries) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.008.001.02">
      <CstmrDrctDbtInitn>
        <GrpHdr>
          <MsgId>MSG-1</MsgId>
          <CreDtTm>2026-11-01T10:00:00</CreDtTm>
          <NbOfTxs>#{length(entries)}</NbOfTxs>
          <CtrlSum>0.00</CtrlSum>
          <InitgPty><Nm>Vermietung</Nm></InitgPty>
        </GrpHdr>
        <PmtInf>
          <PmtInfId>PMT-1</PmtInfId>
          <PmtMtd>DD</PmtMtd>
          <PmtTpInf>
            <SvcLvl><Cd>SEPA</Cd></SvcLvl>
            <LclInstrm><Cd>CORE</Cd></LclInstrm>
            <SeqTp>RCUR</SeqTp>
          </PmtTpInf>
          <ReqdColltnDt>2026-11-15</ReqdColltnDt>
          <Cdtr><Nm>Vermietung</Nm></Cdtr>
          <CdtrAcct><Id><IBAN>#{creditor_iban}</IBAN></Id></CdtrAcct>
          <CdtrSchmeId>
            <Id>
              <PrvtId>
                <Othr>
                  <Id>#{@creditor_id}</Id>
                  <SchmeNm><Prtry>SEPA</Prtry></SchmeNm>
                </Othr>
              </PrvtId>
            </Id>
          </CdtrSchmeId>
          #{Enum.map_join(entries, "\n", &debit/1)}
        </PmtInf>
      </CstmrDrctDbtInitn>
    </Document>
    """
  end

  defp debit({reference, debtor_iban, debtor_name, amount, end_to_end_id}) do
    """
    <DrctDbtTxInf>
      <PmtId><EndToEndId>#{end_to_end_id}</EndToEndId></PmtId>
      <InstdAmt Ccy="EUR">#{amount}</InstdAmt>
      <DrctDbtTx>
        <MndtRltdInf>
          <MndtId>#{reference}</MndtId>
          <DtOfSgntr>2024-01-15</DtOfSgntr>
        </MndtRltdInf>
      </DrctDbtTx>
      <DbtrAgt><FinInstnId><BIC>COBADEFFXXX</BIC></FinInstnId></DbtrAgt>
      <Dbtr><Nm>#{debtor_name}</Nm></Dbtr>
      <DbtrAcct><Id><IBAN>#{debtor_iban}</IBAN></Id></DbtrAcct>
      <RmtInf><Ustrd>Miete November</Ustrd></RmtInf>
    </DrctDbtTxInf>
    """
  end
end
