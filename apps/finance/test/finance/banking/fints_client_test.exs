defmodule Finance.Banking.FinTSClientTest do
  use Finance.DataCase, async: false

  import Ecto.Query

  alias Finance.Accounts
  alias Finance.Banking.{BankConnection, FinTSClient, FinTSState, PinCache}
  alias Finance.Repo
  alias FinTS.{Envelope, Segments, Wire}

  @fixtures Path.expand("../../../../fints/test/fixtures", __DIR__)
  @vop "comdirect_vop_response.fints"
  @confirm "comdirect_vop_confirm_response.fints"

  setup %{scope: scope} do
    PinCache.delete(FinTSClient.pin_key(scope, "native"))
    on_exit(fn -> PinCache.delete(FinTSClient.pin_key(scope, "native")) end)
    :ok
  end

  test "requires a registered product id before asking for the PIN", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    previous_config = Application.get_env(:finance, :fints)
    previous_env = System.get_env("FINTS_PRODUCT_ID")
    Application.put_env(:finance, :fints, [])
    System.delete_env("FINTS_PRODUCT_ID")

    on_exit(fn ->
      Application.put_env(:finance, :fints, previous_config)
      if previous_env, do: System.put_env("FINTS_PRODUCT_ID", previous_env)
    end)

    on_challenge = fn _challenge -> flunk("must not ask for the PIN") end

    assert {:error, :missing_product_id} =
             FinTSClient.sync(scope, "native", on_challenge: on_challenge)
  end

  test "syncs a native connection", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    assert {:ok, summary} =
             FinTSClient.sync(scope, "native",
               transport: transport,
               on_challenge: fn challenge ->
                 send(parent, {:challenge, challenge})
                 "12345"
               end
             )

    # The PIN prompt names the FinTS login for password managers.
    assert_received {:challenge, %{"type" => "password", "username" => "99999999"}}
    assert summary.accounts >= 1
    assert summary.inserted >= 1

    connection = Repo.get!(BankConnection, summary.connection_id)
    assert connection.metadata["profile"] == "native"

    state = Repo.get_by!(FinTSState, bank_connection_id: connection.id)
    assert state.system_id == "SYSTEM"
    assert state.bpd_version == 57
    assert state.upd_version == 2

    assert FinTSClient.pin_cached?(scope, "native")
    assert_receive {:request, _login}

    assert Repo.exists?(from(t in Finance.Transaction, where: t.status == "PDNG"))

    # The library's structs arrive in the ledger with their values intact.
    credit = Repo.get_by!(Finance.Transaction, external_id: "SVC-CREDIT/1")
    assert Decimal.equal?(credit.amount, "66.97")
    assert credit.booking_date == ~D[2026-11-06]
    assert credit.payer == "MAX MUSTERMANN"
    assert credit.status == "BOOK"
  end

  describe "account owner from the UPD" do
    setup %{scope: scope} do
      connection = connection(scope, "native")
      state(connection, system_id: "SYSTEM")
      transport = fn _url, body, _opts -> {:ok, response(Wire.decode!(body))} end
      %{connection: connection, transport: transport}
    end

    test "fills an empty owner", %{scope: scope, transport: transport} do
      assert {:ok, _summary} =
               FinTSClient.sync(scope, "native",
                 transport: transport,
                 on_challenge: fn _challenge -> "12345" end
               )

      owners =
        Repo.all(from(a in Finance.Account, where: a.user_id == ^scope.user.id, select: a.owner))

      assert owners != []
      assert Enum.all?(owners, &(&1 == "XXX XXXXXXXXX"))
    end

    test "keeps an owner the user entered",
         %{scope: scope, connection: connection, transport: transport} do
      {:ok, account} =
        Accounts.create_account(scope, %{
          name: "Girokonto",
          iban: "XX99999999999999999999",
          owner: "Eigener Name"
        })

      account
      |> Ecto.Changeset.change(bank_connection_id: connection.id)
      |> Repo.update!()

      assert {:ok, _summary} =
               FinTSClient.sync(scope, "native",
                 transport: transport,
                 on_challenge: fn _challenge -> "12345" end
               )

      assert Repo.get!(Finance.Account, account.id).owner == "Eigener Name"
    end
  end

  describe "cached PIN after a failed sync" do
    setup %{scope: scope} do
      connection = connection(scope, "native")
      state(connection, system_id: "SYSTEM")
      PinCache.put(FinTSClient.pin_key(scope, "native"), "12345")
      :ok
    end

    test "keeps the PIN when the transport fails", %{scope: scope} do
      transport = fn _url, _body, _opts -> {:error, :timeout} end

      assert {:error, _reason} = FinTSClient.sync(scope, "native", transport: transport)
      assert FinTSClient.pin_cached?(scope, "native")
    end

    test "keeps the PIN when the TAN approval is cancelled", %{scope: scope} do
      transport = fn _url, _body, _opts -> {:ok, tan_challenge_response()} end
      on_challenge = fn _challenge -> {:error, :user_cancelled} end

      assert {:error, {:challenge_failed, :user_cancelled}} =
               FinTSClient.sync(scope, "native", transport: transport, on_challenge: on_challenge)

      assert FinTSClient.pin_cached?(scope, "native")
    end

    test "forgets the PIN when the bank rejects the login", %{scope: scope} do
      transport = fn _url, _body, _opts -> {:ok, bank_error_response("9931")} end

      assert {:error, {:bank, _errors}} = FinTSClient.sync(scope, "native", transport: transport)
      refute FinTSClient.pin_cached?(scope, "native")
    end
  end

  test "persists the TAN method the bank allows", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM", tan_method: "902")

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      {:ok, response(request)}
    end

    assert {:ok, summary} =
             FinTSClient.sync(scope, "native",
               transport: transport,
               on_challenge: fn _challenge -> "12345" end
             )

    stored = Repo.get_by!(FinTSState, bank_connection_id: summary.connection_id)
    assert stored.tan_method == "901"
  end

  test "fetches a history window on request", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    assert {:ok, _summary} =
             FinTSClient.sync(scope, "native",
               transport: transport,
               history: 30,
               on_challenge: fn _challenge -> "12345" end
             )

    assert_receive {:request, _login}
    assert_receive {:request, _balance}
    assert_receive {:request, transactions_request}

    hkcaz =
      transactions_request
      |> inner_segments()
      |> Enum.find(&(segment_type(&1) == "HKCAZ"))

    assert {:ok, hkcaz} = Segments.decode(hkcaz)
    assert hkcaz.fields.date_start == Date.add(Date.utc_today(), -30)
  end

  test "syncs depots natively", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    assert {:ok, summary} =
             FinTSClient.sync_depots(scope, "native",
               transport: transport,
               on_challenge: fn _challenge -> "12345" end
             )

    assert summary == %{depots: 1, positions: 1}

    depot = Repo.get_by!(Finance.Depot, user_id: scope.user.id)
    assert depot.name == "comdirect bank XXXXX"

    [holding] = Repo.preload(depot, :holdings).holdings
    assert holding.name == "SIEMENS AG"
    assert holding.isin == "DE0007236101"
    assert holding.wkn == "716460"
    assert Decimal.equal?(holding.quantity, Decimal.new("10.00"))
    assert Decimal.equal?(holding.current_price, Decimal.new("176.34"))
    assert Decimal.equal?(Finance.Holding.current_value(holding), Decimal.new("1763.40"))

    assert_fints_depot_request(parent)
    assert FinTSClient.pin_cached?(scope, "native")
  end

  test "sends a native transfer", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    params = %{
      account_iban: "XX99999999999999999999",
      account_name: "XXX XXXXXXXXX",
      creditor_iban: "DE02120300000000202051",
      creditor_bic: "BYLADEM1001",
      creditor_name: "REWE Markt GmbH",
      amount: "1.00",
      remittance: "Test",
      end_to_end_id: "E2E-TEST"
    }

    assert {:ok, result} =
             FinTSClient.transfer(scope, "native", params,
               transport: transport,
               on_challenge: fn _challenge -> "123456" end
             )

    assert result["ok"] == true
    assert result["status"] == "accepted"
    assert FinTSClient.pin_cached?(scope, "native")
  end

  test "downloads statements natively", %{scope: scope} do
    connection = connection(scope, "native")
    state(connection, system_id: "SYSTEM")

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    account =
      account
      |> Ecto.Changeset.change(
        bank_connection_id: connection.id,
        iban: "XX99999999999999999999",
        external_id: "999999999"
      )
      |> Repo.update!()

    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    assert {:ok, [statement]} =
             FinTSClient.fetch_statements(scope, account,
               transport: transport,
               on_challenge: fn _challenge -> "12345" end,
               known: [{2026, 1}]
             )

    assert statement.number == 2
    assert statement.year == 2026
    assert statement.name == "Kontoauszug Februar"
    assert statement.data =~ "%PDF-"
    assert FinTSClient.pin_cached?(scope, "native")
  end

  test "sets up a native profile", %{scope: scope} do
    parent = self()

    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      {:ok, response(request)}
    end

    params = %{
      profile: "native",
      bank_code: "20041111",
      login: "99999999",
      server: "https://example.invalid/fints",
      pin: "12345",
      bank_name: "comdirect bank",
      product_id: "finance",
      product_version: "1.0",
      days: 30
    }

    assert {:ok, summary} =
             FinTSClient.setup_profile(scope, params, transport: transport)

    connection = Repo.get!(BankConnection, summary.connection_id)
    assert connection.metadata["profile"] == "native"

    state = Repo.get_by!(FinTSState, bank_connection_id: connection.id)
    assert state.system_id != "0"
    assert state.user_id == "99999999"
    assert state.bpd_version == 57
    assert state.tan_method == "901"

    # Without a configured TAN method the synchronisation runs one-step (999)
    # without HKTAN; the following login uses the chosen method with HKTAN.
    assert_receive {:request, sync_request}
    sync = inner_segments(sync_request)
    assert "HKSYN" in Enum.map(sync, &segment_type/1)
    refute "HKTAN" in Enum.map(sync, &segment_type/1)
    assert security_function(sync) == "999"

    assert_receive {:request, _close_sync}
    assert_receive {:request, login_request}
    login = inner_segments(login_request)
    assert "HKTAN" in Enum.map(login, &segment_type/1)
    assert security_function(login) == "901"

    assert FinTSClient.pin_cached?(scope, "native")
  end

  test "reuses an existing FinTS connection when setting up again", %{scope: scope} do
    {:ok, existing} =
      %BankConnection{user_id: scope.user.id}
      |> BankConnection.changeset(%{
        provider: "fints",
        aspsp_name: "comdirect bank",
        institution_id: "20041111",
        metadata: %{"profile" => "native"}
      })
      |> Repo.insert()

    transport = fn _url, body, _opts -> {:ok, response(Wire.decode!(body))} end

    params = %{
      profile: "native",
      bank_code: "20041111",
      login: "99999999",
      server: "https://example.invalid/fints",
      pin: "12345",
      bank_name: existing.aspsp_name,
      product_id: "finance",
      product_version: "1.0",
      days: 30
    }

    assert {:ok, summary} =
             FinTSClient.setup_profile(scope, params, transport: transport)

    assert summary.connection_id == existing.id

    connection = Repo.get!(BankConnection, existing.id)
    assert connection.metadata["profile"] == "native"
  end

  defp connection(scope, profile) do
    {:ok, connection} =
      %BankConnection{user_id: scope.user.id}
      |> BankConnection.changeset(%{
        provider: "fints",
        aspsp_name: "comdirect bank",
        institution_id: "20041111",
        metadata: %{"profile" => profile}
      })
      |> Repo.insert()

    connection
  end

  defp state(connection, opts) do
    {:ok, state} =
      %FinTSState{
        bank_connection_id: connection.id,
        system_id: Keyword.get(opts, :system_id, "SYSTEM"),
        user_id: "99999999",
        customer_id: "99999999",
        endpoint: "https://example.invalid/fints",
        product_name: "finance",
        product_version: "1.0",
        bpd_version: 57,
        upd_version: 2,
        tan_method: Keyword.get(opts, :tan_method, "901")
      }
      |> Repo.insert()

    state
  end

  defp response(request) do
    types = request |> inner_segments() |> Enum.map(&segment_type/1)

    cond do
      "HKSYN" in types ->
        fixture("comdirect_setup_response.fints")

      "HKIDN" in types and "HKTAN" in types ->
        fixture("comdirect_login_response.fints")

      "HKSAL" in types ->
        fixture("comdirect_saldo_response.fints")

      "HKCAZ" in types ->
        hicaz_response()

      "HKWPD" in types ->
        hiwpd_response()

      "HKKAU" in types ->
        statement_list_response()

      "HKEKA" in types ->
        statement_pdf_response()

      "HKVPP" in types ->
        fixture(@vop)

      "HKVPA" in types ->
        fixture(@confirm)

      "HKEND" in types ->
        success_response()

      true ->
        success_response()
    end
  end

  defp hicaz_response do
    camt = fixture("camt/camt_052_001_08.xml")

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

  defp hiwpd_response do
    holdings = """
    :20:STARTUMS\r
    :16R:GENL\r
    :16R:FIN\r
    :35B:ISIN DE0007236101\r
    /DE/716460\r
    SIEMENS AG\r
    :90B::MRKT//ACTU/EUR176,34\r
    :93B::UNIT//+10,00\r
    :19A::HOLD//EUR1.763,40\r
    :16S:FIN\r
    :16S:GENL\r
    """

    hiwpd = [["HIWPD", "2", "6"], [{:binary, holdings}]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hiwpd]
      })

    binary
  end

  defp assert_fints_depot_request(_parent) do
    assert_receive {:request, _login}
    assert_receive {:request, request}

    hkwpd = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKWPD"))
    assert {:ok, hkwpd} = Segments.decode(hkwpd)
    assert hkwpd.version == 6
    assert hkwpd.fields.account.account_number == "999999999"
    assert hkwpd.fields.account.bank_identifier.bank_code == "20041111"
  end

  defp statement_list_response do
    hikau = [["HIKAU", "3", "2"], "2", "0", "J", "2026", "20260131"]
    hir = [["HIRMG", "2", "2"], ["0010", "", "ok"]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hikau, hir]
      })

    binary
  end

  defp statement_pdf_response do
    pdf = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

    hieka = [
      ["HIEKA", "3", "5"],
      "3",
      ["20260101", "20260131"],
      "20260131",
      "2026",
      "2",
      [{:binary, pdf}],
      nil,
      nil,
      nil,
      "XX99999999999999999999",
      "COBADEHDXXX",
      "Kontoauszug",
      "Februar"
    ]

    hir = [["HIRMG", "2", "2"], ["0010", "", "ok"]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hieka, hir]
      })

    binary
  end

  defp success_response do
    hir = [["HIRMG", "2", "2"], ["0010", "", "ok"]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hir]
      })

    binary
  end

  defp tan_challenge_response do
    hirmg = [["HIRMG", "2", "2"], ["0010", "", "ok"]]
    hirms = [["HIRMS", "3", "2", "4"], ["0030", "", "Freigabe erforderlich"]]
    hitan = [["HITAN", "4", "6", "4"], "4", "", "ref-1", "Bitte freigeben"]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hirmg, hirms, hitan]
      })

    binary
  end

  defp bank_error_response(code) do
    hir = [["HIRMG", "2", "2"], [code, "", "PIN falsch"]]

    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [hir]
      })

    binary
  end

  defp inner_segments(request) do
    case Enum.find(request, &(segment_type(&1) == "HNVSD")) do
      nil -> request
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp security_function(segments) do
    {:ok, hnshk} = segments |> Enum.find(&(segment_type(&1) == "HNSHK")) |> Segments.decode()
    hnshk.fields.security_function
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil

  defp fixture(name), do: Path.join(@fixtures, name) |> File.read!()
end
