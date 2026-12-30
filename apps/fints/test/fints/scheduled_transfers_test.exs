defmodule FinTS.ScheduledTransfersTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Envelope, Params, ScheduledTransfers, Segments, Wire}

  @iban "XX99999999999999999999"
  @pain_urn "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09"

  setup do
    params = %Params{
      bank_identifier: %{country: "280", bank_code: "20041111"},
      accounts: [
        %{
          account_number: "999999999",
          subaccount: nil,
          bank_country: "280",
          bank_code: "20041111",
          iban: @iban
        }
      ],
      sepa_formats: [@pain_urn, "urn:iso:std:iso:20022:tech:xsd:pain.008.001.08"],
      jobs: %{"HKCSB" => true, "HKCSL" => true},
      parameter_versions: %{"HICSBS" => [1], "HICSLS" => [1]}
    }

    session = %Dialog{
      endpoint: "https://example.invalid/fints",
      bank: %{country: "280", bank_code: "20041111"},
      customer_id: "99999999",
      system_id: "SYSTEM",
      user_id: "99999999",
      pin: "12345",
      product_name: "finance",
      product_version: "0.1",
      transport: nil,
      timeout: 30_000,
      dialog_id: "DIALOG",
      message_number: 2,
      params: params
    }

    %{session: session}
  end

  test "lists scheduled transfers page by page", %{session: session} do
    parent = self()
    Process.put(:page, 0)

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      page = Process.get(:page)
      Process.put(:page, page + 1)
      {:ok, list_response(page)}
    end

    assert {:ok, [rent, gift], _session} =
             ScheduledTransfers.list(%{session | transport: transport}, @iban)

    assert rent.order_id == "ORDER-1"
    assert rent.account_iban == @iban
    assert rent.creditor_name == "Max Mustermann"
    assert rent.amount == Decimal.new("850.00")
    assert rent.remittance == "Miete"
    assert rent.end_to_end_id == "E2E-1"
    assert rent.execution_date == ~D[2027-02-01]
    assert rent.deletable
    assert rent.changeable
    assert rent.sepa_descriptor == @pain_urn
    assert rent.pain =~ "<Ustrd>Miete</Ustrd>"

    assert gift.order_id == "ORDER-2"
    refute gift.deletable
    refute gift.changeable

    assert_receive {:request, first}
    assert_receive {:request, second}

    assert {:ok, first} = request_segment(first, "HKCSB")
    assert first.fields.account.iban == @iban
    assert first.fields.supported_sepa_messages.sepa_descriptor == @pain_urn
    assert first.fields.touchdown_point == nil

    assert {:ok, second} = request_segment(second, "HKCSB")
    assert second.fields.touchdown_point == "NEXT-PAGE"
  end

  test "deletes a listed order with its order id and the bank's pain", %{session: session} do
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, envelope([[["HIRMS", "4", "2", "3"], ["0010", "", "Zur Löschung vorgemerkt."]]])}
    end

    {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], @iban)

    assert {:ok, "0010", _session} =
             ScheduledTransfers.delete(%{session | transport: transport}, order)

    assert_receive {:request, request}
    assert {:ok, hkcsl} = request_segment(request, "HKCSL")
    assert hkcsl.version == 1
    assert hkcsl.fields.order_id == "ORDER-1"
    assert hkcsl.fields.account.iban == @iban
    assert hkcsl.fields.sepa_descriptor == @pain_urn
    assert hkcsl.fields.sepa_pain_message == order.pain

    hktan = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.segment_type == "HKCSL"
  end

  test "reports a bank error on delete", %{session: session} do
    transport = fn _url, _body, _opts ->
      {:ok,
       envelope([
         [["HIRMS", "4", "2", "3"], ["9210", "", "Auftrag nicht vorhanden."]]
       ])}
    end

    {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], @iban)

    assert {:error, _reason} = ScheduledTransfers.delete(%{session | transport: transport}, order)
  end

  test "refuses orders without an id or marked as not deletable", %{session: session} do
    {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], @iban)

    assert {:error, :missing_order_id} =
             ScheduledTransfers.delete(session, %{order | order_id: nil})

    assert {:error, :not_deletable} =
             ScheduledTransfers.delete(session, %{order | deletable: false})
  end

  test "reports banks without the jobs", %{session: session} do
    params = %{session.params | jobs: %{"HKCAZ" => true}, parameter_versions: %{}}
    session = %{session | params: params}

    assert {:error, :not_supported} = ScheduledTransfers.list(session, @iban)

    {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], @iban)
    assert {:error, :not_supported} = ScheduledTransfers.delete(session, order)
  end

  test "rejects an account that is not in the UPD", %{session: session} do
    assert {:error, :unknown_account} = ScheduledTransfers.list(session, "DE00000000000000000000")
  end

  describe "change/4" do
    @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")
    @vop Path.join(__DIR__, "../fixtures/comdirect_vop_response.fints")

    # A comdirect session that offers HKCSA, with an order listed for its account.
    defp change_setup(session) do
      {:ok, params} = @login |> File.read!() |> Params.from_message()
      params = %{params | parameter_versions: Map.put(params.parameter_versions, "HICSAS", [1])}
      iban = hd(params.accounts).iban
      {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], iban)
      {%{session | params: params}, order}
    end

    test "sends the complete changed order with its id and the listed schema", %{
      session: session
    } do
      {session, order} = change_setup(session)
      parent = self()

      confirm =
        envelope([
          [["HIRMS", "4", "2", "3"], ["0020", "", "Auftrag ausgeführt."]],
          [["HICSA", "5", "1", "3"], "ORDER-2", "ORDER-1"]
        ])

      transport = fn _url, body, _opts ->
        request = Wire.decode!(body)
        send(parent, {:request, request})
        types = request |> inner_segments() |> Enum.map(&segment_type/1)
        {:ok, if("HKVPA" in types, do: confirm, else: File.read!(@vop))}
      end

      changes = %{
        amount: Decimal.new("900.00"),
        requested_execution_date: ~D[2027-03-01],
        remittance: "Miete neu"
      }

      assert {:ok, %{"status" => "accepted", "bank_reference" => "ORDER-2"}, _session} =
               ScheduledTransfers.change(%{session | transport: transport}, order, changes,
                 on_challenge: fn _challenge -> "987654" end,
                 bics: %{"20041111" => "COBADEHDXXX"}
               )

      assert_receive {:request, first}
      inner = inner_segments(first)
      assert Enum.map(inner, &segment_type/1) == ["HNSHK", "HKVPP", "HKCSA", "HKTAN", "HNSHA"]

      assert {:ok, hkcsa} =
               inner |> Enum.find(&(segment_type(&1) == "HKCSA")) |> Segments.decode()

      assert hkcsa.fields.order_id == "ORDER-1"
      assert hkcsa.fields.sepa_descriptor == @pain_urn
      assert hkcsa.fields.account.iban == order.account_iban

      pain = hkcsa.fields.sepa_pain_message
      assert pain =~ ~s(xmlns="#{@pain_urn}")
      assert pain =~ ~s(<InstdAmt Ccy="EUR">900.00</InstdAmt>)
      assert pain =~ "<ReqdExctnDt>2027-03-01</ReqdExctnDt>"
      assert pain =~ "<Ustrd>Miete neu</Ustrd>"
      assert pain =~ "<Nm>Max Mustermann</Nm>"
      assert pain =~ "<IBAN>DE89370400440532013000</IBAN>"
      assert pain =~ "<EndToEndId>E2E-1</EndToEndId>"

      assert {:ok, hktan} =
               inner |> Enum.find(&(segment_type(&1) == "HKTAN")) |> Segments.decode()

      assert hktan.fields.segment_type == "HKCSA"
    end

    test "keeps unchanged fields from the listed order", %{session: session} do
      {session, order} = change_setup(session)
      parent = self()

      transport = fn _url, body, _opts ->
        send(parent, {:request, Wire.decode!(body)})
        {:ok, File.read!(@vop)}
      end

      _result =
        ScheduledTransfers.change(%{session | transport: transport}, order, %{
          remittance: "Nur Zweck"
        })

      assert_receive {:request, first}
      hkcsa = first |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCSA"))
      assert {:ok, hkcsa} = Segments.decode(hkcsa)
      assert hkcsa.fields.sepa_pain_message =~ ~s(<InstdAmt Ccy="EUR">850.00</InstdAmt>)
      assert hkcsa.fields.sepa_pain_message =~ "<ReqdExctnDt>2027-02-01</ReqdExctnDt>"
    end

    test "refuses orders without an id or marked as not changeable", %{session: session} do
      {session, order} = change_setup(session)

      assert {:error, :missing_order_id} =
               ScheduledTransfers.change(session, %{order | order_id: nil}, %{})

      assert {:error, :not_changeable} =
               ScheduledTransfers.change(session, %{order | changeable: false}, %{})
    end

    test "reports banks without HKCSA", %{session: session} do
      {:ok, [order]} = ScheduledTransfers.parse([hicsb("ORDER-1", "Miete", "E2E-1")], @iban)
      assert {:error, :not_supported} = ScheduledTransfers.change(session, order, %{})
    end
  end

  defp list_response(0) do
    envelope([
      hicsb("ORDER-1", "Miete", "E2E-1"),
      [["HIRMS", "5", "2", "3"], ["3040", "", "Weitere Daten folgen", "NEXT-PAGE"]]
    ])
  end

  defp list_response(1), do: envelope([hicsb("ORDER-2", "Geschenk", "E2E-2", ["N", "N"])])

  defp hicsb(order_id, remittance, end_to_end_id, flags \\ []) do
    [
      ["HICSB", "4", "1", "3"],
      [@iban, "COBADEFFXXX"],
      @pain_urn,
      {:binary, pain(remittance, end_to_end_id)},
      order_id
    ] ++ flags
  end

  defp pain(remittance, end_to_end_id) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="#{@pain_urn}">
      <CstmrCdtTrfInitn>
        <GrpHdr><MsgId>M1</MsgId><NbOfTxs>1</NbOfTxs></GrpHdr>
        <PmtInf>
          <PmtInfId>P1</PmtInfId>
          <PmtMtd>TRF</PmtMtd>
          <ReqdExctnDt><Dt>2027-02-01</Dt></ReqdExctnDt>
          <Dbtr><Nm>Erika Musterfrau</Nm></Dbtr>
          <DbtrAcct><Id><IBAN>#{@iban}</IBAN></Id></DbtrAcct>
          <CdtTrfTxInf>
            <PmtId><EndToEndId>#{end_to_end_id}</EndToEndId></PmtId>
            <Amt><InstdAmt Ccy="EUR">850.00</InstdAmt></Amt>
            <Cdtr><Nm>Max Mustermann</Nm></Cdtr>
            <CdtrAcct><Id><IBAN>DE89370400440532013000</IBAN></Id></CdtrAcct>
            <RmtInf><Ustrd>#{remittance}</Ustrd></RmtInf>
          </CdtTrfTxInf>
        </PmtInf>
      </CstmrCdtTrfInitn>
    </Document>
    """
  end

  defp envelope(segments) do
    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: segments
      })

    binary
  end

  defp request_segment(request, type) do
    request |> inner_segments() |> Enum.find(&(segment_type(&1) == type)) |> Segments.decode()
  end

  defp inner_segments(request) do
    case Enum.find(request, &(segment_type(&1) == "HNVSD")) do
      nil -> request
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
