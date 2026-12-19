defmodule FinTS.DepotsTest do
  use ExUnit.Case, async: true

  alias FinTS.{Depots, Dialog, Envelope, Params, Segments, Wire}

  @holdings """
  :20:STARTUMS\r
  :16R:GENL\r
  :28E:1/ONLY\r
  :13A::STAT//20261117\r
  :16R:FIN\r
  :35B:ISIN DE0007236101\r
  /DE/716460\r
  SIEMENS AG\r
  :90B::MRKT//ACTU/EUR176,34\r
  :93B::UNIT//+10,00\r
  :19A::HOLD//EUR1.763,40\r
  :98A::PRIC//20261117120000\r
  :70E::GENL//1//EUR\r
  //2//Aktien\r
  :16S:FIN\r
  :16R:FIN\r
  :35B:ISIN DE0001102309\r
  /DE/110230\r
  BUNDESOBLIGATION 2025\r
  :90B::MRKT//PRCT/98,45\r
  :93B::FAMT//EUR1.000,00\r
  :19A::HOLD//EUR984,50\r
  :16S:FIN\r
  :16S:GENL\r
  """

  setup do
    params = %Params{
      bank_identifier: %{country: "280", bank_code: "20041111"},
      accounts: [depot_account()],
      jobs: %{"HKWPD" => true},
      parameter_versions: %{"HIWPDS" => [5]}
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

  test "parses shares and bonds from the MT535 holdings" do
    assert [share, bond] = Depots.parse_holdings(@holdings)

    assert share.name == "SIEMENS AG"
    assert share.isin == "DE0007236101"
    assert share.wkn == "716460"
    assert share.type == "Aktie"
    assert share.quantity == "10.00"
    assert share.nominal == nil
    assert share.current_price == "176.34"
    assert share.currency == "EUR"
    assert share.price_updated_at == ~U[2026-11-17 12:00:00Z]

    assert bond.name == "BUNDESOBLIGATION 2025"
    assert bond.isin == "DE0001102309"
    assert bond.type == "Sonstiges"
    assert bond.quantity == "1000.00"
    assert bond.nominal == "1000.00"
    assert bond.current_price == "0.9845"
    assert bond.currency == "EUR"
  end

  test "fetches holdings with HKWPD and returns the depot account", %{session: session} do
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      response =
        if "HKWPD" in types do
          hiwpd_response(@holdings)
        else
          success_response()
        end

      {:ok, response}
    end

    assert {:ok, [depot], _session} = Depots.fetch(%{session | transport: transport})

    assert depot.display_id == "Depot"
    assert depot.external_id == "20041111:123456703:Depot"
    assert length(depot.positions) == 2

    assert_receive {:request, request}

    hkwpd = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKWPD"))
    assert {:ok, hkwpd} = Segments.decode(hkwpd)
    assert hkwpd.version == 5
    assert hkwpd.fields.account.account_number == "123456703"
    assert hkwpd.fields.account.subaccount_number == "Depot"
    assert hkwpd.fields.account.bank_code == "20041111"
    assert hkwpd.fields.max_number_responses == 999

    hktan = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.segment_type == "HKWPD"
  end

  test "uses HKWPD version 6 for newer parameter sets", %{session: session} do
    params = %{session.params | parameter_versions: %{"HIWPDS" => [5, 6]}}

    assert {:ok, version} = hkwpd_version(%{session | params: params})
    assert version == 6
  end

  test "reports a bank without HKWPD", %{session: session} do
    params = %{session.params | jobs: %{"HKWPD" => false}}

    assert {:error, :not_supported} = Depots.fetch(%{session | params: params})
  end

  test "reports a session without depot accounts", %{session: session} do
    account = %{
      depot_account()
      | iban: "DE89370400440532013000",
        subaccount: "Girokonto",
        allowed_transactions: []
    }

    params = %{session.params | accounts: [account]}

    assert {:error, :no_depots} = Depots.fetch(%{session | params: params})
  end

  defp depot_account do
    %{
      account_number: "123456703",
      subaccount: "Depot",
      bank_country: "280",
      bank_code: "20041111",
      iban: nil,
      customer_id: "37129247",
      account_type: nil,
      currency: "EUR",
      owner_1: "Jonas Hinrichs",
      owner_2: nil,
      product: "Depot",
      limit: nil,
      allowed_transactions: [%{transaction: "HKWPD", required_signatures: 1}]
    }
  end

  # Sends an empty successful HKWPD response and returns the version the client
  # requested, so the version selection can be asserted.
  defp hkwpd_version(session) do
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      response =
        if "HKWPD" in (request |> inner_segments() |> Enum.map(&segment_type/1)) do
          hiwpd_response("")
        else
          success_response()
        end

      {:ok, response}
    end

    case Depots.fetch(%{session | transport: transport}) do
      {:ok, _depots, _session} ->
        assert_receive {:request, request}
        hkwpd = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKWPD"))
        {:ok, hkwpd} = Segments.decode(hkwpd)
        {:ok, hkwpd.version}

      other ->
        other
    end
  end

  defp hiwpd_response(holdings) do
    hiwpd = [["HIWPD", "2", "5"], [{:binary, holdings}]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hiwpd]
      })

    binary
  end

  defp success_response do
    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [[["HIRMG", "2", "2"], ["0010", "", "ok"]]]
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
