defmodule FinTS.StandingOrdersTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Envelope, Params, Segments, StandingOrders, Wire}

  @iban "XX99999999999999999999"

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
      sepa_formats: [
        "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09",
        "urn:iso:std:iso:20022:tech:xsd:pain.008.001.08"
      ],
      jobs: %{"HKCDB" => true},
      parameter_versions: %{"HICDBS" => [1, 2]}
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

  test "fetches standing orders page by page", %{session: session} do
    parent = self()
    Process.put(:hkcdb_page, 0)

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      page = Process.get(:hkcdb_page, 0)
      Process.put(:hkcdb_page, page + 1)
      {:ok, hkcdb_response(page)}
    end

    assert {:ok, %{@iban => [rent, gym]}, _session} =
             StandingOrders.fetch(%{session | transport: transport})

    assert rent.order_id == "ORDER-1"
    assert rent.account_iban == @iban
    assert rent.creditor_name == "Max Mustermann"
    assert rent.creditor_iban == "DE89370400440532013000"
    assert rent.creditor_bic == "COBADEFFXXX"
    assert rent.amount == Decimal.new("850.00")
    assert rent.currency == "EUR"
    assert rent.remittance == "Miete"
    assert rent.end_to_end_id == nil
    assert rent.first_date == ~D[2025-01-01]
    assert rent.time_unit == "M"
    assert rent.interval == 1
    assert rent.execution_day == 1
    assert rent.last_date == nil

    assert gym.order_id == "ORDER-2"
    assert gym.interval == 3
    assert gym.last_date == ~D[2027-12-15]

    assert_receive {:request, first}
    assert_receive {:request, second}

    first = first |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCDB"))
    assert {:ok, first} = Segments.decode(first)
    assert first.version == 1
    assert first.fields.account.iban == @iban
    assert first.fields.touchdown_point == nil

    assert first.fields.supported_sepa_messages.sepa_descriptor ==
             "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09"

    second = second |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCDB"))
    assert {:ok, second} = Segments.decode(second)
    assert second.fields.touchdown_point == "NEXT-PAGE"
  end

  test "reports a bank without HKCDB", %{session: session} do
    params = %{session.params | jobs: %{"HKCAZ" => true}, parameter_versions: %{}}
    assert {:error, :not_supported} = StandingOrders.fetch(%{session | params: params})
  end

  test "skips accounts whose UPD does not allow HKCDB", %{session: session} do
    [account] = session.params.accounts
    account = Map.put(account, :allowed_transactions, [%{transaction: "HKCAZ"}])
    params = %{session.params | accounts: [account]}

    assert {:ok, %{}, _session} = StandingOrders.fetch(%{session | params: params})
  end

  test "reads a pain.001.001.03 message with a text execution date" do
    xml = pain("pain.001.001.03", "<ReqdExctnDt>2026-03-15</ReqdExctnDt>", "BIC")

    assert {:ok, payment} = StandingOrders.parse_pain(xml)
    assert payment.execution_date == ~D[2026-03-15]
    assert payment.creditor_bic == "COBADEFFXXX"
    assert payment.end_to_end_id == nil
  end

  test "falls back to the pain execution date without schedule details" do
    segment = [
      ["HICDB", "4", "1", "3"],
      [@iban, "COBADEFFXXX"],
      "urn:iso:std:iso:20022:tech:xsd:pain.001.001.03",
      {:binary, pain("pain.001.001.03", "<ReqdExctnDt>2026-03-15</ReqdExctnDt>", "BIC")}
    ]

    assert {:ok, [order]} = StandingOrders.parse([segment], @iban)
    assert order.first_date == ~D[2026-03-15]
    assert order.order_id == nil
    assert order.time_unit == nil
  end

  defp hkcdb_response(0) do
    envelope([
      hicdb("ORDER-1", "Miete", "850.00", ["20250101", "M", "1", "1"]),
      [["HIRMS", "5", "2", "3"], ["3040", "", "Weitere Daten folgen", "NEXT-PAGE"]]
    ])
  end

  defp hkcdb_response(1) do
    envelope([hicdb("ORDER-2", "Fitness", "29.90", ["20250115", "M", "3", "15", "20271215"])])
  end

  defp hicdb(order_id, remittance, amount, details) do
    xml =
      pain(
        "pain.001.001.09",
        "<ReqdExctnDt><Dt>1999-01-01</Dt></ReqdExctnDt>",
        "BICFI",
        remittance,
        amount
      )

    [
      ["HICDB", "4", "1", "3"],
      [@iban, "COBADEFFXXX"],
      "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09",
      {:binary, xml},
      order_id,
      details
    ]
  end

  defp pain(version, date, bic_tag, remittance \\ "Miete", amount \\ "850.00") do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:#{version}">
      <CstmrCdtTrfInitn>
        <GrpHdr><MsgId>M1</MsgId><NbOfTxs>1</NbOfTxs></GrpHdr>
        <PmtInf>
          <PmtInfId>P1</PmtInfId>
          <PmtMtd>TRF</PmtMtd>
          #{date}
          <Dbtr><Nm>Erika Musterfrau</Nm></Dbtr>
          <DbtrAcct><Id><IBAN>#{@iban}</IBAN></Id></DbtrAcct>
          <CdtTrfTxInf>
            <PmtId><EndToEndId>NOTPROVIDED</EndToEndId></PmtId>
            <Amt><InstdAmt Ccy="EUR">#{amount}</InstdAmt></Amt>
            <CdtrAgt><FinInstnId><#{bic_tag}>COBADEFFXXX</#{bic_tag}></FinInstnId></CdtrAgt>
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

  defp inner_segments(request) do
    case Enum.find(request, &(segment_type(&1) == "HNVSD")) do
      nil -> request
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
