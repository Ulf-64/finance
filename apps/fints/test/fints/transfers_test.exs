defmodule FinTS.TransfersTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Params, Segments, Transfers, Wire}

  @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")
  @vop Path.join(__DIR__, "../fixtures/comdirect_vop_response.fints")
  @confirm Path.join(__DIR__, "../fixtures/comdirect_vop_confirm_response.fints")
  @mismatch Path.join(__DIR__, "../fixtures/comdirect_transfer_9076_response.fints")

  setup do
    {:ok, params} = @login |> File.read!() |> Params.from_message()
    account = hd(params.accounts)

    session = %Dialog{
      endpoint: "https://example.invalid/fints",
      bank: %{country: "280", bank_code: "20041111"},
      customer_id: "99999999",
      system_id: "SYSTEM",
      user_id: "99999999",
      pin: "12345",
      product_name: "finance",
      product_version: "1.0",
      transport: nil,
      timeout: 30_000,
      dialog_id: "DIALOG",
      message_number: 2,
      params: params
    }

    %{
      session: session,
      params: %{
        account_iban: account.iban,
        account_name: account.owner_1,
        creditor_iban: "DE02120300000000202051",
        creditor_bic: "BYLADEM1001",
        creditor_name: "REWE Markt GmbH",
        amount: "12.34",
        remittance: "Wocheneinkauf",
        end_to_end_id: "E2E-123",
        requested_execution_date: ~D[2026-11-21]
      }
    }
  end

  test "sends VoP check, waits for TAN and confirms with HKVPA", %{
    session: session,
    params: params
  } do
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      if "HKVPA" in types do
        {:ok, File.read!(@confirm)}
      else
        {:ok, File.read!(@vop)}
      end
    end

    assert {:ok, result, _session} =
             Transfers.execute(%{session | transport: transport}, params,
               on_challenge: fn _challenge -> "987654" end,
               bics: %{"20041111" => "COBADEHDXXX"}
             )

    assert result["ok"] == true
    assert result["status"] == "accepted"
    assert result["vop"] != nil

    assert_receive {:request, check_request}
    check_inner = inner_segments(check_request)
    assert types(check_inner) == ["HNSHK", "HKVPP", "HKCCS", "HKTAN", "HNSHA"]

    hkccs = Enum.find(check_inner, &(segment_type(&1) == "HKCCS"))
    assert {:ok, hkccs} = Segments.decode(hkccs)
    assert hkccs.fields.account.iban == params.account_iban
    assert hkccs.fields.sepa_descriptor == "urn:iso:std:iso:20022:tech:xsd:pain.001.003.03"
    assert String.starts_with?(hkccs.fields.sepa_pain_message, "<?xml")
    assert hkccs.fields.sepa_pain_message =~ params.creditor_name

    hktan = Enum.find(check_inner, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "4"
    assert hktan.fields.segment_type == "HKCCS"

    assert_receive {:request, confirm_request}
    confirm_inner = inner_segments(confirm_request)
    assert types(confirm_inner) == ["HNSHK", "HKVPA", "HKTAN", "HNSHA"]

    hkvpa = Enum.find(confirm_inner, &(segment_type(&1) == "HKVPA"))
    assert {:ok, hkvpa} = Segments.decode(hkvpa)
    assert is_binary(hkvpa.fields.vop_id)

    hktan = Enum.find(confirm_inner, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "2"
    assert hktan.fields.task_reference == "47289990"

    hnsha = Enum.find(confirm_inner, &(segment_type(&1) == "HNSHA"))
    assert {:ok, hnsha} = Segments.decode(hnsha)
    assert hnsha.fields.user_defined_signature.tan == "987654"
  end

  test "returns a vop challenge when the name check is required", %{
    session: session,
    params: params
  } do
    transport = fn _url, _body, _opts -> {:ok, File.read!(@mismatch)} end

    assert {:vop, challenge, _session} =
             Transfers.execute(%{session | transport: transport}, params,
               on_challenge: fn _challenge -> "987654" end
             )

    assert challenge["type"] == "vop"
  end

  test "rejects a vop mismatch when asked to", %{session: session, params: params} do
    transport = fn _url, _body, _opts -> {:ok, mismatch_with_tan_response()} end

    assert {:error, {:vop_rejected, _challenge}} =
             Transfers.execute(%{session | transport: transport}, params,
               on_challenge: fn _challenge -> "987654" end,
               on_vop: fn _challenge -> :reject end
             )
  end

  test "rejects missing transfer parameters", %{session: session} do
    assert {:error, {:missing_param, :creditor_iban}} =
             Transfers.execute(session, %{account_iban: "DE1"})
  end

  test "rejects amounts that pain.001 cannot represent", %{session: session, params: params} do
    for amount <- ["1.234,56", "10.555", "0", "-5.00", "abc"] do
      assert {:error, {:invalid_amount, ^amount}} =
               Transfers.execute(session, %{params | amount: amount})
    end
  end

  defp mismatch_with_tan_response do
    hirms = [["HIRMS", "4", "2", "3"], ["0030", "", "TAN-Eingabe erforderlich."]]
    hitan = [["HITAN", "5", "6", "3"], "4", "", "ref-1", "Bitte freigeben"]

    hivpp = [
      ["HIVPP", "6", "1", "4"],
      {:binary, <<1, 2, 3>>},
      ["20261121", "120000"],
      "",
      "sepade.pain.002.001.10.xsd",
      "",
      ["DE02120300000000202051", "", "Max Mustermann", "", "RVNM", "Name weicht ab"],
      "Hinweis"
    ]

    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hirms, hitan, hivpp]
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

  defp types(segments), do: Enum.map(segments, &segment_type/1)
end
