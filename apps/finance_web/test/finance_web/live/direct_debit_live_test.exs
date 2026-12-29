defmodule FinanceWeb.DirectDebitLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Accounts
  alias Finance.DirectDebits

  setup :register_and_log_in_user

  defp account!(scope) do
    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Vermietung",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    account
  end

  defp mandate!(scope, overrides \\ %{}) do
    {:ok, mandate} =
      DirectDebits.create_mandate(
        scope,
        Map.merge(
          %{
            "creditor_id" => "DE98ZZZ09999999999",
            "mandate_reference" => "M-2024-001",
            "debtor_name" => "Max Mustermann",
            "debtor_iban" => "DE02120300000000202051",
            "mandate_date" => "2024-01-15"
          },
          overrides
        )
      )

    mandate
  end

  defp collection_attrs(account, mandate) do
    %{
      "account_id" => to_string(account.id),
      "mandate_id" => to_string(mandate.id),
      "amount" => "120.50",
      "collection_date" => "2026-11-15",
      "remittance" => "Miete November"
    }
  end

  test "explains the missing mandate", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/payments/direct-debits")

    assert html =~ "Noch keine Lastschriften"
    assert has_element?(view, "#direct-debits-no-mandate")
    refute has_element?(view, "#new-collection")
  end

  test "creates a collection from a mandate", %{conn: conn, scope: scope} do
    account = account!(scope)
    mandate = mandate!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments/direct-debits")
    view |> element("#new-collection") |> render_click()

    view
    |> element("#collection-form")
    |> render_submit(%{"collection" => collection_attrs(account, mandate)})

    assert [collection] = DirectDebits.list_draft_collections(scope)
    assert has_element?(view, "#collection-#{collection.id}", "Max Mustermann")
    assert has_element?(view, "#collection-#{collection.id}", "Entwurf")
  end

  test "shows the mandate's sequence read-only", %{conn: conn, scope: scope} do
    account = account!(scope)
    mandate = mandate!(scope, %{"sequence_type" => "FRST"})

    {:ok, view, _html} = live(conn, ~p"/payments/direct-debits")
    view |> element("#new-collection") |> render_click()

    view
    |> element("#collection-form")
    |> render_change(%{"collection" => %{"account_id" => account.id, "mandate_id" => mandate.id}})

    assert has_element?(
             view,
             "#collection-form select[name='collection[sequence_type]'][disabled]"
           )

    assert has_element?(
             view,
             "#collection-form select[name='collection[sequence_type]'] option[value='FRST'][selected]"
           )
  end

  test "rejects a collection without a mandate", %{conn: conn, scope: scope} do
    account = account!(scope)
    mandate = mandate!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments/direct-debits")
    view |> element("#new-collection") |> render_click()

    html =
      view
      |> element("#collection-form")
      |> render_submit(%{
        "collection" => collection_attrs(account, mandate) |> Map.put("mandate_id", "")
      })

    assert html =~ "Bitte ein Mandat auswählen."
    assert DirectDebits.list_draft_collections(scope) == []
  end

  test "imports a pain.008 file", %{conn: conn, scope: scope} do
    _account = account!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments/direct-debits")

    file =
      file_input(view, "#pain008-upload-form", :pain008, [
        %{name: "lastschriften.xml", content: pain008(), type: "application/xml"}
      ])

    render_upload(file, "lastschriften.xml")
    html = render_submit(view, "import", %{})

    assert html =~ "Lastschriften übernommen"
    assert has_element?(view, "#direct-debits")
    assert [mandate] = DirectDebits.list_mandates(scope)
    assert mandate.debtor_name == "Max Mustermann"
    assert length(DirectDebits.list_draft_collections(scope)) == 1
  end

  test "lists mandates and creates one", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/payments/mandates")
    assert has_element?(view, "#mandates-empty")

    view |> element("#new-mandate") |> render_click()

    view
    |> element("#mandate-form")
    |> render_submit(%{
      "mandate" => %{
        "creditor_id" => "DE98ZZZ09999999999",
        "mandate_reference" => "M-2024-001",
        "debtor_name" => "Max Mustermann",
        "debtor_iban" => "DE02120300000000202051",
        "mandate_date" => "2024-01-15",
        "sequence_type" => "RCUR",
        "local_instrument" => "CORE",
        "active" => "true"
      }
    })

    assert [mandate] = DirectDebits.list_mandates(scope)
    assert has_element?(view, "#mandate-#{mandate.id}", "Max Mustermann")
  end

  defp pain008 do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.008.001.02">
      <CstmrDrctDbtInitn>
        <GrpHdr>
          <MsgId>MSG-1</MsgId>
          <CreDtTm>2026-11-01T10:00:00</CreDtTm>
          <NbOfTxs>1</NbOfTxs>
          <CtrlSum>120.50</CtrlSum>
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
          <CdtrAcct><Id><IBAN>DE89370400440532013000</IBAN></Id></CdtrAcct>
          <CdtrSchmeId>
            <Id>
              <PrvtId>
                <Othr>
                  <Id>DE98ZZZ09999999999</Id>
                  <SchmeNm><Prtry>SEPA</Prtry></SchmeNm>
                </Othr>
              </PrvtId>
            </Id>
          </CdtrSchmeId>
          <DrctDbtTxInf>
            <PmtId><EndToEndId>E2E-1</EndToEndId></PmtId>
            <InstdAmt Ccy="EUR">120.50</InstdAmt>
            <DrctDbtTx>
              <MndtRltdInf>
                <MndtId>M-2024-001</MndtId>
                <DtOfSgntr>2024-01-15</DtOfSgntr>
              </MndtRltdInf>
            </DrctDbtTx>
            <Dbtr><Nm>Max Mustermann</Nm></Dbtr>
            <DbtrAcct><Id><IBAN>DE02120300000000202051</IBAN></Id></DbtrAcct>
            <RmtInf><Ustrd>Miete November</Ustrd></RmtInf>
          </DrctDbtTxInf>
        </PmtInf>
      </CstmrDrctDbtInitn>
    </Document>
    """
  end
end
