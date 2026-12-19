defmodule FinTS.DialogTest do
  use ExUnit.Case, async: true

  alias FinTS.{Challenge, Dialog, Segments, Wire}

  @bpd Path.join(__DIR__, "../fixtures/comdirect_anonymous_bpd_response.fints")
  @dkb Path.join(__DIR__, "../fixtures/dkb_9078_response.fints")
  @dkb_bpd Path.join(__DIR__, "../fixtures/dkb_anonymous_bpd_response.fints")
  @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")
  @setup Path.join(__DIR__, "../fixtures/comdirect_setup_response.fints")

  test "fetches BPD/UPD over an anonymous dialog and closes it" do
    bpd_response = File.read!(@bpd)
    parent = self()
    counter = :counters.new(1, [])

    transport = fn url, body, _opts ->
      :counters.add(counter, 1, 1)
      index = :counters.get(counter, 1)
      send(parent, {:request, index, url, Wire.decode!(body)})

      if index == 1, do: {:ok, bpd_response}, else: {:ok, ""}
    end

    assert {:ok, %{params: params, dialog_id: dialog_id}} =
             Dialog.fetch_params(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "20041111"},
               product_name: "finance",
               product_version: "0.1",
               transport: transport
             )

    assert params.bpd_version == 57
    assert params.bank_name == "comdirect bank"
    assert params.upd_version == 1
    assert params.accounts == []

    assert_receive {:request, 1, "https://example.invalid/fints", request}
    assert types(request) == ["HNHBK", "HKIDN", "HKVVB", "HNHBS"]

    assert [["HNHBK", "1", "3"], size, "300", "0", "1"] = hd(request)
    assert String.to_integer(size) > 0

    hkidn = Enum.find(request, &(segment_type(&1) == "HKIDN"))
    assert {:ok, hkidn} = Segments.decode(hkidn)
    assert hkidn.fields.customer_id == "9999999999"
    assert hkidn.fields.system_id == "0"

    hkvbb = Enum.find(request, &(segment_type(&1) == "HKVVB"))
    assert {:ok, hkvbb} = Segments.decode(hkvbb)
    assert hkvbb.fields.product_name == "finance"
    assert hkvbb.fields.language == "1"

    assert_receive {:request, 2, "https://example.invalid/fints", end_request}
    assert types(end_request) == ["HNHBK", "HKEND", "HNHBS"]

    hkend = Enum.find(end_request, &(segment_type(&1) == "HKEND"))
    assert {:ok, hkend} = Segments.decode(hkend)
    assert hkend.fields.dialog_id == dialog_id
  end

  test "returns bank errors instead of params" do
    transport = fn _url, _body, _opts -> {:ok, File.read!(@dkb)} end

    assert {:error, {:bank, errors}} =
             Dialog.fetch_params(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "12030000"},
               product_name: "finance",
               transport: transport
             )

    assert Enum.any?(errors, &(&1.code == "9078"))
    assert Enum.any?(errors, &(&1.code == "9800"))

    # DKB sends a 0x13 control character where a dash belongs.
    assert Enum.find(errors, &(&1.code == "9078")).text ==
             "Dialog abgebrochen - FinTS-Produkt ist nicht registriert."
  end

  test "converts ISO-8859-1 bank messages to UTF-8" do
    # Same byte length, so the message header stays valid: "nicht" -> "ung\xFCl".
    response =
      @dkb
      |> File.read!()
      |> String.replace("nicht registriert", <<"ung", 0xFC, "l registriert">>)

    transport = fn _url, _body, _opts -> {:ok, response} end

    assert {:error, {:bank, errors}} =
             Dialog.fetch_params(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "12030000"},
               product_name: "finance",
               transport: transport
             )

    assert Enum.find(errors, &(&1.code == "9078")).text ==
             "Dialog abgebrochen - FinTS-Produkt ist ungül registriert."
  end

  test "returns transport errors" do
    transport = fn _url, _body, _opts -> {:error, :timeout} end

    assert {:error, :timeout} =
             Dialog.fetch_params(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "20041111"},
               product_name: "finance",
               transport: transport
             )
  end

  test "requires a registered product ID" do
    transport = fn _url, _body, _opts -> flunk("no request without a product ID") end

    assert_raise KeyError, ~r/:product_name/, fn ->
      Dialog.fetch_params(
        endpoint: "https://example.invalid/fints",
        bank: %{country: "280", bank_code: "20041111"},
        transport: transport
      )
    end
  end

  test "logs in with PIN and reads the UPD" do
    response = File.read!(@login)
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, response}
    end

    assert {:ok, session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "20041111"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               system_id: "SYSTEM",
               transport: transport
             )

    assert length(session.params.accounts) == 4
    assert session.system_id == "SYSTEM"

    assert_receive {:request, request}
    assert types(request) == ["HNHBK", "HNVSK", "HNVSD", "HNHBS"]

    inner = inner_segments(request)
    assert types(inner) == ["HNSHK", "HKIDN", "HKVVB", "HKTAN", "HNSHA"]

    hkidn = Enum.find(inner, &(segment_type(&1) == "HKIDN"))
    assert {:ok, hkidn} = Segments.decode(hkidn)
    assert hkidn.fields.customer_id == "99999999"
    assert hkidn.fields.system_id == "SYSTEM"
    assert hkidn.fields.system_id_status == "1"

    hnshk = Enum.find(inner, &(segment_type(&1) == "HNSHK"))
    assert {:ok, hnshk} = Segments.decode(hnshk)
    assert hnshk.fields.security_profile.security_method_version == 2
    assert hnshk.fields.security_function == "901"

    hktan = Enum.find(inner, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "4"
    assert hktan.fields.segment_type == "HKIDN"

    hnsha = Enum.find(inner, &(segment_type(&1) == "HNSHA"))
    assert {:ok, hnsha} = Segments.decode(hnsha)
    assert hnsha.fields.user_defined_signature.pin == "12345"
  end

  test "adopts the TAN method the bank allows" do
    response = File.read!(@login)
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, response}
    end

    assert {:ok, session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "20041111"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               system_id: "SYSTEM",
               security_function: "902",
               transport: transport
             )

    # The BPD lists 901 and 902, but 3920 only allows mobileTAN (901).
    assert session.security_function == "901"

    assert {:ok, _session} = Dialog.close(session)
    assert_receive {:request, _login}
    assert_receive {:request, close_request}

    hnshk =
      close_request
      |> inner_segments()
      |> Enum.find(&(segment_type(&1) == "HNSHK"))

    assert {:ok, hnshk} = Segments.decode(hnshk)
    assert hnshk.fields.security_function == "901"
  end

  test "obtains a new system id with HKSYN" do
    response = File.read!(@setup)
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, response}
    end

    assert {:ok, session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "20041111"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               synchronize: true,
               transport: transport
             )

    assert session.system_id != "0"
    assert session.params.bpd_version == 57
    assert session.params.accounts == []

    assert_receive {:request, request}
    inner = inner_segments(request)
    assert types(inner) == ["HNSHK", "HKIDN", "HKVVB", "HKSYN", "HKTAN", "HNSHA"]

    hkidn = Enum.find(inner, &(segment_type(&1) == "HKIDN"))
    assert {:ok, hkidn} = Segments.decode(hkidn)
    assert hkidn.fields.system_id == "0"
    assert hkidn.fields.system_id_status == "1"

    hksyn = Enum.find(inner, &(segment_type(&1) == "HKSYN"))
    assert {:ok, hksyn} = Segments.decode(hksyn)
    assert hksyn.fields.synchronization_mode == "0"

    # PSD2: the synchronisation needs strong authentication like a login.
    hktan = Enum.find(inner, &(segment_type(&1) == "HKTAN"))
    assert [["HKTAN", _number, "6"] | _fields] = hktan
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "4"
    assert hktan.fields.segment_type == "HKIDN"
  end

  test "synchronises one-step with 999 while the TAN method is unknown" do
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, File.read!(@setup)}
    end

    assert {:ok, _session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "12030000"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               synchronize: true,
               security_function: "999",
               transport: transport
             )

    assert_receive {:request, request}
    inner = inner_segments(request)
    assert types(inner) == ["HNSHK", "HKIDN", "HKVVB", "HKSYN", "HNSHA"]

    assert {:ok, hnshk} = inner |> Enum.find(&(segment_type(&1) == "HNSHK")) |> Segments.decode()
    assert hnshk.fields.security_function == "999"
    assert hnshk.fields.security_profile.security_method_version == 1
  end

  test "sends HKTAN v7 when the bank lists HITANS v7" do
    {:ok, params} = @dkb_bpd |> File.read!() |> FinTS.Params.from_message()
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, allowed_methods_response(["940"])}
    end

    assert {:ok, session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "12030000"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               system_id: "SYSTEM",
               security_function: "940",
               params: params,
               transport: transport
             )

    assert session.security_function == "940"

    assert_receive {:request, request}
    hktan = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKTAN"))
    assert [["HKTAN", _number, "7"] | _fields] = hktan
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "4"
  end

  test "prefers the app method among the allowed TAN methods" do
    {:ok, params} = @dkb_bpd |> File.read!() |> FinTS.Params.from_message()

    transport = fn _url, _body, _opts ->
      {:ok, allowed_methods_response(["910", "913", "940"])}
    end

    assert {:ok, session} =
             Dialog.open(
               endpoint: "https://example.invalid/fints",
               bank: %{country: "280", bank_code: "12030000"},
               product_name: "finance",
               user_id: "99999999",
               pin: "12345",
               synchronize: true,
               security_function: "999",
               params: params,
               transport: transport
             )

    assert session.security_function == "940"
  end

  test "sends a text TAN with process 2" do
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, success_response()}
    end

    assert {:ok, _segments, _session} =
             Dialog.submit_tan(
               session(transport),
               %Challenge{decoupled: false, task_reference: "ref-1"},
               "987654"
             )

    assert_receive {:request, request}
    inner = inner_segments(request)
    assert types(inner) == ["HNSHK", "HKTAN", "HNSHA"]

    hktan = Enum.find(inner, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "2"
    assert hktan.fields.task_reference == "ref-1"
    assert hktan.fields.further_tan_follows == false

    hnsha = Enum.find(inner, &(segment_type(&1) == "HNSHA"))
    assert {:ok, hnsha} = Segments.decode(hnsha)
    assert hnsha.fields.user_defined_signature.pin == "12345"
    assert hnsha.fields.user_defined_signature.tan == "987654"
  end

  test "polls a decoupled challenge with process S" do
    parent = self()

    transport = fn _url, body, _opts ->
      send(parent, {:request, Wire.decode!(body)})
      {:ok, success_response()}
    end

    assert {:ok, _segments, _session} =
             Dialog.submit_tan(session(transport), %Challenge{
               decoupled: true,
               task_reference: "ref-1"
             })

    assert_receive {:request, request}
    inner = inner_segments(request)

    hktan = Enum.find(inner, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.tan_process == "S"
    assert hktan.fields.task_reference == "ref-1"
    # The status query names the segment that needed the TAN.
    assert hktan.fields.segment_type == "HKIDN"
    assert hktan.fields.further_tan_follows == false

    hnsha = Enum.find(inner, &(segment_type(&1) == "HNSHA"))
    assert {:ok, hnsha} = Segments.decode(hnsha)
    assert hnsha.fields.user_defined_signature.tan == nil
  end

  test "converts an ISO-8859-1 TAN challenge text to UTF-8" do
    hirms = [["HIRMS", "3", "2", "3"], ["0030", "", "TAN erforderlich"]]
    hitan = [["HITAN", "4", "6", "3"], "4", "", "ref-2", <<"Bitte best", 0xE4, "tigen">>]

    {:ok, response} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hirms, hitan]
      })

    transport = fn _url, _body, _opts -> {:ok, response} end

    assert {:tan, challenge, _session} =
             Dialog.submit_tan(session(transport), %Challenge{task_reference: "ref-1"}, "987654")

    assert challenge.text == "Bitte bestätigen"
    assert challenge.task_reference == "ref-2"
  end

  describe "request_with_tan/4" do
    @hksal %{type: "HKSAL", number: 99, version: 5, fields: %{all_accounts: false}}

    test "answers the challenge with the callback's TAN" do
      parent = self()
      counter = :counters.new(1, [])

      transport = fn _url, body, _opts ->
        :counters.add(counter, 1, 1)
        send(parent, {:request, Wire.decode!(body)})

        if :counters.get(counter, 1) == 1,
          do: {:ok, challenge_response()},
          else: {:ok, success_response()}
      end

      on_challenge = fn challenge ->
        send(parent, {:challenge, challenge})
        {:ok, "987654"}
      end

      assert {:ok, _segments, _session} =
               Dialog.request_with_tan(session(transport), [@hksal], "HKSAL", on_challenge)

      assert_receive {:challenge, %Challenge{task_reference: "ref-2"}}
      assert_receive {:request, _first}
      assert_receive {:request, second}

      hktan = second |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKTAN"))
      assert {:ok, hktan} = Segments.decode(hktan)
      assert hktan.fields.tan_process == "2"
      assert hktan.fields.task_reference == "ref-2"
    end

    test "returns the challenge without a callback" do
      transport = fn _url, _body, _opts -> {:ok, challenge_response()} end

      assert {:tan, %Challenge{task_reference: "ref-2"}, _session} =
               Dialog.request_with_tan(session(transport), [@hksal], "HKSAL", nil)
    end

    test "returns the callback's error" do
      transport = fn _url, _body, _opts -> {:ok, challenge_response()} end

      assert {:error, {:challenge_failed, :cancelled}} =
               Dialog.request_with_tan(session(transport), [@hksal], "HKSAL", fn _challenge ->
                 {:error, :cancelled}
               end)
    end

    test "gives up after three rejected TANs" do
      parent = self()
      transport = fn _url, _body, _opts -> {:ok, challenge_response()} end

      on_challenge = fn _challenge ->
        send(parent, :asked)
        "000000"
      end

      assert {:tan, _challenge, _session} =
               Dialog.request_with_tan(session(transport), [@hksal], "HKSAL", on_challenge)

      for _attempt <- 1..3, do: assert_receive(:asked)
      refute_receive :asked
    end
  end

  defp session(transport) do
    %Dialog{
      endpoint: "https://example.invalid/fints",
      bank: %{country: "280", bank_code: "20041111"},
      customer_id: "99999999",
      system_id: "SYSTEM",
      user_id: "99999999",
      pin: "12345",
      product_name: "finance",
      product_version: "0.1",
      transport: transport,
      timeout: 30_000,
      dialog_id: "DIALOG",
      message_number: 2,
      params: %FinTS.Params{},
      tan_segment: "HKIDN"
    }
  end

  defp success_response do
    hir = [["HIRMG", "2", "2"], ["0010", "", "ok"]]

    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hir]
      })

    binary
  end

  defp challenge_response do
    hirms = [["HIRMS", "3", "2", "3"], ["0030", "", "TAN erforderlich"]]
    hitan = [["HITAN", "4", "6", "3"], "4", "", "ref-2", "Bitte TAN eingeben"]

    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hirms, hitan]
      })

    binary
  end

  defp allowed_methods_response(codes) do
    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 1,
        security: nil,
        segments: [
          [["HIRMG", "2", "2"], ["0010", "", "ok"]],
          [["HIRMS", "3", "2", "3"], ["3920", "", "Zugelassene TAN-Verfahren" | codes]]
        ]
      })

    binary
  end

  defp inner_segments(request) do
    case Enum.find(request, &(segment_type(&1) == "HNVSD")) do
      nil -> request
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp types(segments), do: Enum.map(segments, &segment_type/1)
  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
