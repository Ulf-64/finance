defmodule FinTS.TransactionsTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Envelope, Params, Segments, Transactions, Wire}

  @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")

  @empty_camt """
  <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.052.001.02">
    <BkToCstmrAcctRpt><Rpt><Id>1</Id></Rpt></BkToCstmrAcctRpt>
  </Document>
  """

  @pending_camt """
  <Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.052.001.02">
    <BkToCstmrAcctRpt>
      <Rpt>
        <Ntry>
          <Amt Ccy="EUR">5.00</Amt>
          <CdtDbtInd>DBIT</CdtDbtInd>
          <Sts><Cd>PDNG</Cd></Sts>
          <BookgDt><Dt>2026-11-18</Dt></BookgDt>
        </Ntry>
      </Rpt>
    </BkToCstmrAcctRpt>
  </Document>
  """

  @mt940 """
  :20:STARTUMSE
  :25:DE89370400440532013000
  :60F:C261101EUR100,00
  :61:2611061106CR66,97NTRFNONREF//SVC-CREDIT/1
  :86:?00GUTSCHRIFT?20EREF+E2E-1?21Sparplan?32MAX MUSTERMANN
  :62F:C261106EUR166,97
  """

  setup do
    {:ok, params} = @login |> File.read!() |> Params.from_message()
    account = params.accounts |> Enum.find(&is_binary(&1.iban))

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

    %{session: session, account: account}
  end

  test "follows the touchdown point and collects all HICAZ segments", %{
    session: session,
    account: account
  } do
    parent = self()
    camt = File.read!(Path.join(__DIR__, "../fixtures/camt/camt_052_001_08.xml"))

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      if first_page?(request) do
        {:ok, response([{camt, nil}], "NEXT-PAGE")}
      else
        {:ok, response([{camt, @pending_camt}], nil)}
      end
    end

    assert {:ok, transactions, _session} =
             Transactions.fetch(
               %{session | transport: transport},
               account,
               ~D[2026-08-19],
               ~D[2026-11-17]
             )

    assert Enum.count(transactions, &(&1.status == :booked)) == 4
    assert Enum.count(transactions, &(&1.status == :pending)) == 3

    assert_receive {:request, first}
    assert_receive {:request, second}

    assert hkcaz(first).fields.touchdown_point == nil
    assert hkcaz(second).fields.touchdown_point == "NEXT-PAGE"
  end

  test "falls back to HKKAZ when HKCAZ is not enabled", %{session: session, account: account} do
    params = %{
      session.params
      | jobs: %{"HKCAZ" => false, "HKKAZ" => true},
        camt_formats: []
    }

    account = %{
      account
      | allowed_transactions:
          Enum.reject(account.allowed_transactions, &(&1.transaction == "HKCAZ"))
    }

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, mt940_response(@mt940)}
    end

    assert {:ok, [transaction], _session} =
             Transactions.fetch(
               %{session | params: params, transport: transport},
               account,
               ~D[2026-11-01],
               ~D[2026-11-17]
             )

    assert transaction.external_id == "SVC-CREDIT/1"
    assert transaction.amount == Decimal.new("66.97")

    assert_receive {:request, request}
    hkkaz = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKKAZ"))
    assert {:ok, hkkaz} = Segments.decode(hkkaz)
    assert hkkaz.version == 7
    assert hkkaz.fields.account.iban == account.iban
    assert hkkaz.fields.date_start == ~D[2026-11-01]
  end

  test "reports an account without HKCAZ and HKKAZ in the UPD", %{
    session: session,
    account: account
  } do
    params = %{
      session.params
      | jobs: %{"HKCAZ" => false, "HKKAZ" => false}
    }

    account = %{account | allowed_transactions: [%{transaction: "HKSAL"}]}

    assert {:error, {:not_cleared, iban}} =
             Transactions.fetch(
               %{session | params: params},
               account,
               ~D[2026-11-01],
               ~D[2026-11-17]
             )

    assert iban == account.iban
  end

  test "splits the period into windows and keeps pending only from the newest", %{
    session: session,
    account: account
  } do
    params = %{session.params | statement_max_days: %{"HKCAZ" => 30}}
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})

      amount =
        case hkcaz(request).fields.date_start do
          ~D[2026-10-18] -> "1.00"
          _other -> "2.00"
        end

      {:ok, response([{@empty_camt, pending_camt(amount)}], nil)}
    end

    assert {:ok, transactions, _session} =
             Transactions.fetch(
               %{session | params: params, transport: transport},
               account,
               ~D[2026-09-01],
               ~D[2026-11-17]
             )

    assert Enum.count(transactions, &(&1.status == :pending)) == 1
    assert Enum.find(transactions, &(&1.status == :pending)).amount == Decimal.new("-1.00")

    assert_receive {:request, first}
    assert_receive {:request, second}
    assert_receive {:request, third}

    assert Enum.map([first, second, third], &hkcaz(&1).fields.date_start) == [
             ~D[2026-10-18],
             ~D[2026-09-17],
             ~D[2026-09-01]
           ]
  end

  test "treats a response without statement segments as empty", %{
    session: session,
    account: account
  } do
    hir = [["HIRMS", "3", "1"], ["3010", "", "Umsatzdaten ab 01.01.2026"]]

    assert {:ok, []} = Transactions.parse_camt([hir])

    transport = fn _url, _body, _opts -> {:ok, response_from([hir])} end

    assert {:ok, [], _session} =
             Transactions.fetch(
               %{session | transport: transport},
               account,
               ~D[2026-11-01],
               ~D[2026-11-17]
             )
  end

  test "keeps a bank error when a statement response has no data", %{
    session: session,
    account: account
  } do
    hir = [["HIRMS", "3", "1"], ["9010", "", "Konto gesperrt"]]
    transport = fn _url, _body, _opts -> {:ok, response_from([hir])} end

    assert {:error, {:bank, [%{code: "9010"}]}} =
             Transactions.fetch(
               %{session | transport: transport},
               account,
               ~D[2026-11-01],
               ~D[2026-11-17]
             )

    assert {:error, {:bank, _responses}} = Transactions.parse_camt([hir])
  end

  defp first_page?(request) do
    request
    |> inner_segments()
    |> Enum.any?(fn segment ->
      case Segments.decode(segment) do
        {:ok, %{type: "HKCAZ", fields: %{touchdown_point: point}}} -> is_nil(point)
        _other -> false
      end
    end)
  end

  defp hkcaz(request) do
    request
    |> inner_segments()
    |> Enum.find(&(segment_type(&1) == "HKCAZ"))
    |> then(fn segment -> elem(Segments.decode(segment), 1) end)
  end

  defp pending_camt(amount) do
    String.replace(@pending_camt, ">5.00<", ">#{amount}<")
  end

  defp response_from(segments) do
    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: segments
      })

    binary
  end

  defp response(documents, touchdown) do
    account = [
      "XX99999999999999999999",
      "COBADEHDXXX",
      "999999999",
      "XXXXXXXXXXXXXXXXX",
      "280",
      "20041111"
    ]

    hicaz =
      Enum.map(documents, fn {booked, pending} ->
        fields =
          [
            ["HICAZ", "3", "1"],
            account,
            "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02",
            [{:binary, booked}]
          ]

        fields = if pending, do: fields ++ [{:binary, pending}], else: fields
        fields
      end)

    segments =
      if touchdown do
        hicaz ++ [[["HIRMS", "3", "1"], ["3040", "", "Aufsetzpunkt", touchdown]]]
      else
        hicaz
      end

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: segments
      })

    binary
  end

  defp mt940_response(mt940) do
    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [[["HIKAZ", "3", "7"], {:binary, mt940}]]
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
