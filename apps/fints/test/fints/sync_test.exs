defmodule FinTS.SyncTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Envelope, Params, Segments, Sync, Wire}

  @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")
  @bpd Path.join(__DIR__, "../fixtures/comdirect_anonymous_bpd_response.fints")
  @saldo Path.join(__DIR__, "../fixtures/comdirect_saldo_response.fints")
  @camt Path.join(__DIR__, "../fixtures/camt/camt_052_001_08.xml")

  setup do
    {:ok, params} = @login |> File.read!() |> Params.from_message()
    params = %{params | accounts: [hd(params.accounts)]}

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

  test "fetches balance and transactions for one account", %{session: session} do
    saldo = File.read!(@saldo)
    camt = File.read!(@camt)
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      response =
        if "HKSAL" in types do
          saldo
        else
          hkcaz_response(camt)
        end

      {:ok, response}
    end

    assert {:ok, [result], _session} =
             Sync.fetch(%{session | transport: transport},
               from: ~D[2026-08-19],
               to: ~D[2026-11-17],
               on_challenge: fn _challenge -> "123456" end
             )

    assert result.account.product == "Girokonto"

    assert result.balance == %FinTS.Balance{
             amount: Decimal.new("9.00"),
             currency: "EUR",
             date: ~D[2026-11-17]
           }

    assert length(result.transactions) == 3
    assert Enum.any?(result.transactions, &(&1.external_id == "SVC-CREDIT/1"))

    assert Enum.any?(
             result.transactions,
             &(&1.status == :pending and &1.amount == Decimal.new("-5.00"))
           )

    assert_receive {:request, hksal_request}
    assert_receive {:request, hkcaz_request}

    hksal = hksal_request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKSAL"))
    assert {:ok, hksal} = Segments.decode(hksal)
    assert hksal.fields.account.account_number == "999999999"
    assert hksal.fields.all_accounts == false

    hktan = hksal_request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "4"
    assert hktan.fields.segment_type == "HKSAL"

    hkcaz = hkcaz_request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCAZ"))
    assert {:ok, hkcaz} = Segments.decode(hkcaz)
    assert hkcaz.fields.account.iban == "XX99999999999999999999"
    assert hkcaz.fields.account.bic == "COBADEHDXXX"

    assert List.wrap(hkcaz.fields.supported_camt_messages.expected_type) == [
             "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02"
           ]

    assert hkcaz.fields.date_start == ~D[2026-08-19]
    assert hkcaz.fields.date_end == ~D[2026-11-17]
  end

  test "picks the HKSAL version the bank offers", %{session: session} do
    dkb = Path.join(__DIR__, "../fixtures/dkb_anonymous_bpd_response.fints")

    for {fixture, expected} <- [{@bpd, "5"}, {dkb, "6"}] do
      {:ok, bpd} = fixture |> File.read!() |> Params.from_message()
      params = %{session.params | parameter_versions: bpd.parameter_versions}
      parent = self()

      transport = fn _url, body, _opts ->
        request = Wire.decode!(body)
        send(parent, {:request, request})
        types = request |> inner_segments() |> Enum.map(&segment_type/1)

        if "HKSAL" in types,
          do: {:ok, File.read!(@saldo)},
          else: {:ok, hkcaz_response(File.read!(@camt))}
      end

      assert {:ok, [result], _session} =
               Sync.fetch(%{session | params: params, transport: transport},
                 from: ~D[2026-08-19],
                 to: ~D[2026-11-17]
               )

      assert result.balance.amount == Decimal.new("9.00")

      assert_receive {:request, hksal_request}
      assert_receive {:request, _hkcaz_request}
      hksal = hksal_request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKSAL"))
      # DKB lists only HISALS v6 to v8, comdirect only v5.
      assert [["HKSAL", _number, ^expected] | _fields] = hksal
    end
  end

  test "reports a missing HISAL" do
    assert {:error, :missing_hisal} = Sync.parse_balance([])
  end

  test "reports a malformed HISAL instead of crashing" do
    assert {:error, {:invalid_hisal, _segment}} =
             Sync.parse_balance([[["HISAL", "3", "5", "3"], "acc"]])
  end

  test "reports a missing HICAZ" do
    assert {:error, :missing_hicaz} = Sync.parse_transactions([])
  end

  test "requests the camt descriptors and only IBAN/BIC", %{session: session} do
    {:ok, bpd} = @bpd |> File.read!() |> Params.from_message()
    params = %{session.params | camt_formats: bpd.camt_formats}
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      response =
        if "HKSAL" in types do
          File.read!(@saldo)
        else
          hkcaz_response(File.read!(@camt))
        end

      {:ok, response}
    end

    session = %{session | params: params, transport: transport}

    assert {:ok, _results, _session} =
             Sync.fetch(session, from: ~D[2026-08-19], to: ~D[2026-11-17])

    assert_receive {:request, _hksal_request}
    assert_receive {:request, request}
    hkcaz = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCAZ"))
    assert {:ok, hkcaz} = Segments.decode_raw(hkcaz)
    [account, messages | _rest] = hkcaz.elements

    assert account == ["XX99999999999999999999", "COBADEHDXXX"]

    assert messages == "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02"
  end

  defp hkcaz_response(camt) do
    account = [
      "XX99999999999999999999",
      "COBADEHDXXX",
      "999999999",
      "XXXXXXXXXXXXXXXXX",
      "280",
      "20041111"
    ]

    hicaz = [
      ["HICAZ", "3", "1"],
      account,
      "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02",
      [{:binary, camt}]
    ]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hicaz]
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
