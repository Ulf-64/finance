defmodule FinTS.ParamsTest do
  use ExUnit.Case, async: true

  alias FinTS.{Params, Wire}

  @fixture Path.join(__DIR__, "../fixtures/comdirect_anonymous_bpd_response.fints")
  @login Path.join(__DIR__, "../fixtures/comdirect_login_response.fints")

  setup do
    {:ok, params} = @fixture |> File.read!() |> Params.from_message()
    %{params: params}
  end

  test "reads the bank parameters", %{params: params} do
    assert params.bpd_version == 57
    assert params.bank_identifier == %{country: "280", bank_code: "20041111"}
    assert params.bank_name == "comdirect bank"
    assert params.number_tasks == 10
    assert params.max_message_length == 200
    assert params.supported_hbci_versions == ["300"]
    assert params.supported_languages == ["1"]
    assert params.communication_address == "https://fints.comdirect.de/fints/"
  end

  test "reads the TAN methods", %{params: params} do
    assert params.tan_version == 6
    assert Enum.map(params.tan_methods, & &1.code) == ["901", "902"]

    mobile_tan = Params.tan_method(params, "901")
    assert mobile_tan.name == "mobileTAN-Verfahren"
    assert mobile_tan.tech_id == "TechnicalId901"
    assert mobile_tan.max_length_input == 6
    assert mobile_tan.text_return_value == "Freigabe durch mobileTAN"

    photo_tan = Params.tan_method(params, "902")
    assert photo_tan.name == "photoTAN-Verfahren"
    assert photo_tan.tech_id == "MS1.0.0"
    assert photo_tan.max_length_input == 7
  end

  test "reads HITANS v7 and prefers it over v6" do
    {:ok, params} =
      Path.join(__DIR__, "../fixtures/dkb_anonymous_bpd_response.fints")
      |> File.read!()
      |> Params.from_message()

    # v6 lists only chipTAN; the DKB App is only in v7.
    assert params.tan_version == 7
    assert Enum.map(params.tan_methods, & &1.code) == ["940", "910", "913"]

    app = Params.tan_method(params, "940")
    assert app.name == "DKB App"
    assert app.decoupled
    assert app.tan_process == "2"

    chip_tan = Params.tan_method(params, "910")
    assert chip_tan.name == "chipTAN manuell"
    assert chip_tan.max_length_input == 6
    refute chip_tan.decoupled
  end

  test "reads VoP and payment formats", %{params: params} do
    assert params.vop.max_transactions == 20
    assert params.vop.notice_structured == true
    assert params.vop.report_complete == "S"
    assert params.vop.batch_allowed == false
    assert params.vop.report_formats == "sepade.pain.002.001.10.xsd"

    assert "HKCCS" in params.vop.payment_order_segments
    assert "HKIPZ" in params.vop.payment_order_segments
    assert "HKCCM" in params.vop.payment_order_segments

    assert "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02" in params.camt_formats
    assert "urn:iso:std:iso:20022:tech:xsd:pain.001.003.03" in params.sepa_formats
    assert "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09" in params.instant_formats
  end

  test "reads the transaction storage limits", %{params: params} do
    assert Params.statement_max_days(params, "HKCAZ") == 9999
    assert Params.statement_max_days(params, "HKKAZ") == 540
    assert params.parameter_versions["HICAZS"] == [1]
    assert params.parameter_versions["HIKAZS"] == [5]
    assert Params.statement_max_days(params, "HKIPZ") == nil
  end

  test "reads PIN/TAN limits and enabled jobs", %{params: params} do
    assert params.pin_tan == %{
             min_pin_length: 6,
             max_pin_length: 6,
             max_tan_length: 6,
             user_id_label: "Zugangsnummer",
             customer_id_label: "Zugangsnummer"
           }

    assert Params.supports?(params, "HKSAL")
    assert Params.supports?(params, "HKCCS")
    assert Params.supports?(params, "HKIPZ")
    refute Params.supports?(params, "HKWPD")
  end

  test "reads the user parameters without accounts" do
    {:ok, params} = Params.from_message(File.read!(@fixture))
    assert params.upd_version == 1
    assert params.user_identifier == "XXXX"
    assert params.accounts == []
  end

  test "reads the accounts from the login UPD" do
    {:ok, params} = Params.from_message(File.read!(@login))

    assert params.upd_version == 2
    assert params.user_identifier == "99999999"

    assert Enum.map(params.accounts, & &1.product) == [
             "Girokonto",
             "Tagesgeld PLUS",
             "Verrechnungskonto",
             "Depot"
           ]

    assert Enum.all?(params.accounts, &(&1.currency == "EUR"))
    assert Enum.count(params.accounts, &is_binary(&1.iban)) == 3

    assert Enum.all?(
             params.accounts,
             &(&1.owner_1 == nil or String.starts_with?(&1.owner_1, "X"))
           )

    assert Enum.all?(params.accounts, &(&1.customer_id == nil or &1.customer_id =~ ~r/^9+$/))

    first = hd(params.accounts)
    assert Params.account(params, first.iban) == first
  end

  test "merges the login UPD into the anonymous BPD" do
    {:ok, bpd} = Params.from_message(File.read!(@fixture))
    merged = Params.parse(Wire.decode!(File.read!(@login)), bpd)

    assert merged.bpd_version == 57
    assert merged.bank_name == "comdirect bank"
    assert merged.upd_version == 2
    assert length(merged.accounts) == 4
    assert Params.supports?(merged, "HKCCS")
  end

  test "reads command versions from the BPD parameter segments" do
    params =
      Params.parse([
        [["HIKAUS", "1", "2"], "999"],
        [["HIEKAS", "2", "5"], "999"]
      ])

    assert params.parameter_versions["HIKAUS"] == [2]
    assert params.parameter_versions["HIEKAS"] == [5]

    assert Params.command_version(params, "HKKAU", [2, 1]) == {:ok, 2}
    assert Params.command_version(params, "HKEKA", [5, 4, 3]) == {:ok, 5}
  end

  test "rejects a command the bank does not list" do
    params = %Params{jobs: %{"HKCAZ" => true}}

    assert Params.command_version(params, "HKKAU", [2, 1]) == :error
    assert Params.command_version(params, "HKEKA", [5, 4, 3]) == :error
  end

  test "lets older states fall back to the newest candidate" do
    params = %Params{}

    assert Params.command_version(params, "HKKAU", [2, 1]) == {:ok, 2}
    assert Params.command_version(params, "HKEKA", [5, 4, 3]) == {:ok, 5}
  end

  test "ignores empty and unknown input" do
    assert Params.parse([]) == %Params{}
    assert {:error, _reason} = Params.from_message("not a fints message")
  end
end
