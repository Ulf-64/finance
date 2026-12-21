defmodule FinTS.StatementsTest do
  use ExUnit.Case, async: true

  alias FinTS.{Dialog, Envelope, Params, Segments, Statements, Wire}

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  setup do
    params = %Params{
      bank_identifier: %{country: "280", bank_code: "20041111"},
      accounts: [
        %{
          account_number: "999999999",
          subaccount: nil,
          bank_country: "280",
          bank_code: "20041111",
          iban: "XX99999999999999999999"
        }
      ],
      jobs: %{"HKKAU" => true, "HKEKA" => true},
      parameter_versions: %{"HIKAUS" => [2], "HIEKAS" => [5]}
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

  test "lists and downloads new statement PDFs", %{session: session} do
    parent = self()
    Process.put(:hkkau_page, 0)

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      segments = inner_segments(request)
      types = Enum.map(segments, &segment_type/1)
      send(parent, {:request, request})

      response =
        cond do
          "HKKAU" in types ->
            page = Process.get(:hkkau_page, 0)
            Process.put(:hkkau_page, page + 1)
            hkkau_response(page)

          "HKEKA" in types ->
            hkeka = Enum.find(segments, &(segment_type(&1) == "HKEKA"))
            {:ok, fields} = Segments.decode(hkeka)
            hkeka_response(fields.fields.statement_number)

          true ->
            success_response()
        end

      {:ok, response}
    end

    assert {:ok, statements, _session} =
             Statements.fetch(
               %{session | transport: transport},
               %{iban: "XX99999999999999999999"},
               known: [{2026, 1}]
             )

    assert [statement] = statements
    assert statement.number == 2
    assert statement.year == 2026
    assert statement.name == "Kontoauszug Februar"
    assert statement.date == ~D[2026-02-28]
    assert statement.receipt_required
    assert statement.receipt_code == Base.encode64("QUITTUNG")
    assert statement.data == @pdf
    assert statement.identifiers == ["fints:20041111:XX99999999999999999999:2026:2"]

    assert_receive {:request, first_list}
    assert_receive {:request, second_list}
    assert_receive {:request, download}

    first = first_list |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKKAU"))
    assert {:ok, first} = Segments.decode(first)
    assert first.fields.account.iban == "XX99999999999999999999"
    assert first.fields.touchdown_point == nil

    second = second_list |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKKAU"))
    assert {:ok, second} = Segments.decode(second)
    assert second.fields.touchdown_point == "NEXT-PAGE"

    hkeka = download |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKEKA"))
    assert {:ok, hkeka} = Segments.decode(hkeka)
    assert hkeka.version == 5
    assert hkeka.fields.statement_format == "3"
    assert hkeka.fields.statement_number == 2
    assert hkeka.fields.statement_year == 2026
  end

  test "reports an unknown account", %{session: session} do
    assert {:error, :account_not_found} =
             Statements.fetch(session, %{iban: "DE89370400440532013000"})
  end

  test "reports a bank without HKKAU/HKEKA", %{session: session} do
    params = %{session.params | jobs: %{"HKCAZ" => true}, parameter_versions: %{}}

    assert {:error, :no_pdf_support} =
             Statements.fetch(%{session | params: params}, %{iban: "XX99999999999999999999"})
  end

  test "uses the national account for HKKAU v1", %{session: session} do
    parent = self()

    params = %{
      session.params
      | parameter_versions: %{"HIKAUS" => [1], "HIEKAS" => [3]}
    }

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      types = request |> inner_segments() |> Enum.map(&segment_type/1)
      send(parent, {:request, request})

      response =
        if "HKKAU" in types do
          single_hkkau_response()
        else
          hkeka_response(1, 3)
        end

      {:ok, response}
    end

    assert {:ok, [_statement], _session} =
             Statements.fetch(%{session | params: params, transport: transport}, %{
               number: "999999999"
             })

    assert_receive {:request, list}
    hkkau = list |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKKAU"))
    assert {:ok, hkkau} = Segments.decode(hkkau)
    assert hkkau.version == 1
    assert hkkau.fields.account.account_number == "999999999"
    assert hkkau.fields.account.bank_identifier.bank_code == "20041111"

    assert_receive {:request, download}
    hkeka = download |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKEKA"))
    assert {:ok, hkeka} = Segments.decode(hkeka)
    assert hkeka.version == 3
    assert hkeka.fields.account.account_number == "999999999"
  end

  describe "HKEKP (bank without HKKAU, e.g. DKB)" do
    setup %{session: session} do
      params = %{
        session.params
        | jobs: %{"HKEKP" => false, "HKCAZ" => true},
          parameter_versions: %{"HIEKPS" => [2, 1]}
      }

      %{session: %{session | params: params}}
    end

    test "fetches unretrieved statements page by page and skips known ones", %{
      session: session
    } do
      parent = self()
      Process.put(:hkekp_page, 0)

      transport = fn _url, body, _opts ->
        request = Wire.decode!(body)
        send(parent, {:request, request})
        page = Process.get(:hkekp_page, 0)
        Process.put(:hkekp_page, page + 1)

        response =
          case page do
            # Base64-encoded PDF plus a touchdown point for the next page
            0 -> envelope([hiekp_v2(1, Base.encode64(@pdf)), touchdown("NEXT-PDF")])
            1 -> envelope([hiekp_v2(2, {:binary, @pdf})])
          end

        {:ok, response}
      end

      assert {:ok, [statement], _session} =
               Statements.fetch(
                 %{session | transport: transport},
                 %{iban: "XX99999999999999999999"},
                 known: [{2026, 2}]
               )

      assert statement.number == 1
      assert statement.year == 2026
      assert statement.name == "Kontoauszug Januar"
      assert statement.date == ~D[2026-01-31]
      assert statement.data == @pdf
      refute statement.receipt_required
      assert statement.identifiers == ["fints:20041111:XX99999999999999999999:2026:1"]

      assert_receive {:request, first}
      assert_receive {:request, second}

      first = first |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKEKP"))
      assert {:ok, first} = Segments.decode(first)
      assert first.version == 2
      assert first.fields.account.iban == "XX99999999999999999999"
      assert first.fields[:statement_number] == nil
      assert first.fields[:touchdown_point] == nil

      second = second |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKEKP"))
      assert {:ok, second} = Segments.decode(second)
      assert second.fields.touchdown_point == "NEXT-PDF"
    end

    test "accepts HIEKP v1 without number and year", %{session: session} do
      params = %{session.params | parameter_versions: %{"HIEKPS" => [1]}}

      transport = fn _url, _body, _opts ->
        {:ok, envelope([[["HIEKP", "4", "1"], Base.encode64(@pdf)]])}
      end

      assert {:ok, [statement], _session} =
               Statements.fetch(
                 %{session | params: params, transport: transport},
                 %{iban: "XX99999999999999999999"}
               )

      assert statement.number == nil
      assert statement.name == "Kontoauszug"
      assert statement.identifiers == []
      assert statement.data == @pdf
    end

    test "rejects data that is not a PDF", %{session: session} do
      transport = fn _url, _body, _opts ->
        {:ok, envelope([[["HIEKP", "4", "1"], Base.encode64("not a pdf")]])}
      end

      assert {:error, :not_a_pdf} =
               Statements.fetch(%{session | transport: transport}, %{
                 iban: "XX99999999999999999999"
               })
    end
  end

  defp hiekp_v2(number, data) do
    [
      ["HIEKP", "4", "2"],
      [data],
      ["20260101", "20260131"],
      "20260131",
      "2026",
      Integer.to_string(number),
      "XX99999999999999999999",
      "BYLADEM1001",
      "Kontoauszug",
      "Januar"
    ]
  end

  defp hkkau_response(page) do
    entries =
      case page do
        0 ->
          [
            hikau(1, "0", true, "2026", "20260131"),
            hikau(2, "2", true, "2026", "20260228")
          ]

        1 ->
          [hikau(3, "0", false, "2026", "20260331")]
      end

    segments = entries ++ if(page == 0, do: [touchdown("NEXT-PAGE")], else: [])
    envelope(segments)
  end

  defp single_hkkau_response do
    envelope([hikau(1, "0", true, "2026", "20260131")])
  end

  defp hikau(number, confirmation, collection, year, date) do
    [
      ["HIKAU", "3", "2"],
      Integer.to_string(number),
      confirmation,
      if(collection, do: "J", else: "N"),
      year,
      date
    ]
  end

  defp touchdown(point) do
    [["HIRMS", "4", "2", "4"], ["3040", "4", "", point]]
  end

  defp hkeka_response(number, version \\ 5) do
    segment =
      if version == 5 do
        [
          ["HIEKA", "4", "5"],
          "3",
          ["20260201", "20260228"],
          "20260228",
          "2026",
          Integer.to_string(number),
          [{:binary, @pdf}],
          nil,
          nil,
          nil,
          "XX99999999999999999999",
          "COBADEHDXXX",
          "Kontoauszug",
          "Februar",
          nil,
          [{:binary, "QUITTUNG"}]
        ]
      else
        [
          ["HIEKA", "4", "3"],
          "3",
          ["20260201", "20260228"],
          [{:binary, @pdf}],
          "XX99999999999999999999",
          "COBADEHDXXX",
          "Kontoauszug",
          "Februar"
        ]
      end

    envelope([segment])
  end

  defp success_response do
    envelope([["HIRMG", "2", "2"], ["0010", "", "ok"]])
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
