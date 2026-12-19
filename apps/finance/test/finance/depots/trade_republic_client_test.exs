defmodule Finance.Depots.TradeRepublicClientTest do
  use ExUnit.Case, async: false

  alias Finance.Depots.TradeRepublicClient

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :trade_republic)

    Application.put_env(:finance, :trade_republic,
      base_url: "http://localhost:#{bypass.port}",
      ws_url: "ws://localhost:#{bypass.port}",
      socket_module: Finance.Depots.TradeRepublicSocketStub
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:finance, :trade_republic, previous)
      else
        Application.delete_env(:finance, :trade_republic)
      end
    end)

    %{bypass: bypass}
  end

  describe "normalize_phone/1" do
    test "keeps an international number" do
      assert TradeRepublicClient.normalize_phone("+49 170 1234567") == "+491701234567"
      assert TradeRepublicClient.normalize_phone("+1 (555) 123-4567") == "+15551234567"
    end

    test "adds the German country code to a national number" do
      assert TradeRepublicClient.normalize_phone("0170 1234567") == "+491701234567"
      assert TradeRepublicClient.normalize_phone("1701234567") == "+491701234567"
    end

    test "accepts the international prefix 00" do
      assert TradeRepublicClient.normalize_phone("0049 170 1234567") == "+491701234567"
      assert TradeRepublicClient.normalize_phone("0043 664 1234567") == "+436641234567"
    end

    test "removes a trunk zero after the country code" do
      assert TradeRepublicClient.normalize_phone("+49 (0) 170 1234567") == "+491701234567"
      assert TradeRepublicClient.normalize_phone("+49 0170 1234567") == "+491701234567"
      assert TradeRepublicClient.normalize_phone("+43 0664 1234567") == "+436641234567"
    end
  end

  describe "login/2" do
    test "starts a login process and keeps the session cookies", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/api/v2/auth/web/login", fn conn ->
        assert Plug.Conn.get_req_header(conn, "x-tr-platform") == ["web-pro"]
        assert [version] = Plug.Conn.get_req_header(conn, "x-tr-app-version")
        assert version != ""
        assert [device] = Plug.Conn.get_req_header(conn, "x-tr-device-info")
        assert {:ok, _device_info} = device |> Base.decode64!() |> Jason.decode()

        {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert Jason.decode!(body) == %{"phoneNumber" => "+491701234567", "pin" => "1234"}

        conn
        |> Plug.Conn.put_resp_header("set-cookie", "JSESSIONID=abc; Path=/; HttpOnly")
        |> json(%{"processId" => "process-1", "countdownInSeconds" => 120})
      end)

      Bypass.expect_once(bypass, "GET", "/api/v2/auth/web/login/processes/process-1", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("set-cookie", "tr_session=session-1; Path=/; Secure")
        |> json(%{"status" => "PENDING", "requiredAction" => nil})
      end)

      assert {:ok, session} = TradeRepublicClient.login("+49 170 1234567", "1234")
      assert session.process_id == "process-1"
      assert session.required_action == nil
      assert session.cookies == %{"JSESSIONID" => "abc", "tr_session" => "session-1"}
    end

    test "maps an invalid login to a readable error", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/api/v2/auth/web/login", fn conn ->
        conn
        |> Plug.Conn.put_status(401)
        |> json(%{"errors" => [%{"errorCode" => "INVALID_CREDENTIALS"}]})
      end)

      assert {:error, {:trade_republic, :login, :invalid_credentials}} =
               TradeRepublicClient.login("+491701234567", "wrong")
    end
  end

  describe "fetch/3" do
    test "returns the pending session so the caller can retry after the push", %{bypass: bypass} do
      Bypass.expect_once(bypass, "GET", "/api/v2/auth/web/login/processes/process-1", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("set-cookie", "tr_session=session-2; Path=/; Secure")
        |> json(%{"status" => "PENDING"})
      end)

      session = %{
        process_id: "process-1",
        required_action: nil,
        cookies: %{"JSESSIONID" => "abc"}
      }

      assert {:error, {:approval_pending, pending}} =
               TradeRepublicClient.fetch(session, nil, :accounts)

      assert pending.cookies["tr_session"] == "session-2"
      assert pending.cookies["JSESSIONID"] == "abc"
    end

    test "requires a code for accounts with an authenticator app" do
      session = %{
        process_id: "process-1",
        required_action: "AUTHENTICATOR_VERIFICATION",
        cookies: %{}
      }

      assert {:error, {:trade_republic, :authenticator, :code_required}} =
               TradeRepublicClient.fetch(session, "", :accounts)
    end

    test "rejects an invalid authenticator code", %{bypass: bypass} do
      Bypass.expect_once(
        bypass,
        "POST",
        "/api/v2/auth/web/login/processes/process-1/authenticator-verification",
        fn conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          assert Jason.decode!(body) == %{"code" => "0000"}

          conn
          |> Plug.Conn.put_status(400)
          |> json(%{"errors" => [%{"errorCode" => "VALIDATION_CODE_INVALID"}]})
        end
      )

      session = %{
        process_id: "process-1",
        required_action: "AUTHENTICATOR_VERIFICATION",
        cookies: %{}
      }

      assert {:error, {:trade_republic, :authenticator, :invalid_authenticator_code}} =
               TradeRepublicClient.fetch(session, "0000", :accounts)
    end

    test "maps portfolio and instrument details for the depots part", %{bypass: bypass} do
      expect_confirmed_login(bypass)
      session = %{process_id: "process-1", required_action: nil, cookies: %{}}

      assert {:ok, result} = TradeRepublicClient.fetch(session, nil, :depots)
      refute Map.has_key?(result, :ledger)

      assert [depot] = result.depots
      assert depot.external_id == "1234567890"
      assert depot.display_id == "1234567890"

      sap = Enum.find(depot.positions, &(&1.isin == "DE0007164600"))
      assert sap.type == "Aktie"
      assert sap.name == "SAP SE"
      assert sap.wkn == "716460"
      assert Decimal.equal?(sap.quantity, Decimal.new("10"))
      assert Decimal.equal?(sap.current_price, Decimal.new("150.0"))
      assert Decimal.equal?(sap.purchase_price, Decimal.new("120.0"))

      etf = Enum.find(depot.positions, &(&1.isin == "IE00B4L5Y983"))
      assert etf.type == "Fonds"
      assert Decimal.equal?(etf.current_price, Decimal.new("90.0"))
    end

    test "maps cash and timeline pages for the accounts part", %{bypass: bypass} do
      expect_confirmed_login(bypass)
      session = %{process_id: "process-1", required_action: nil, cookies: %{}}

      assert {:ok, result} = TradeRepublicClient.fetch(session, nil, :accounts)
      refute Map.has_key?(result, :depots)

      assert [account] = result.ledger["accounts"]
      assert result.ledger["bank_name"] == "Trade Republic"
      assert result.ledger["blz"] == "10012345"
      assert account["iban"] == "DE89370400440532013000"
      assert account["accountnumber"] == "1234567891"

      assert Decimal.equal?(
               Decimal.new(account["balance"]["amount"]),
               Decimal.new("500")
             )

      # Canceled and zero-amount events are dropped; the dividend comes from
      # the localized "Gesamt" text, the others from the amount map.
      transactions = account["transactions"]

      assert Enum.map(transactions, & &1["external_id"]) == [
               "TR-INTEREST",
               "TR-BUY",
               "TR-DIVIDEND",
               "TR-DEPOSIT",
               "TR-INTEREST-OLD",
               "TR-INTEREST-LOST"
             ]

      dividend = Enum.find(transactions, &(&1["external_id"] == "TR-DIVIDEND"))
      assert dividend["amount"] == "12.34"
      assert dividend["booking_date"] == "2026-11-05"
    end

    test "reads interest and dividend payouts with their withheld tax", %{bypass: bypass} do
      expect_confirmed_login(bypass)
      session = %{process_id: "process-1", required_action: nil, cookies: %{}}

      assert {:ok, %{incomes: incomes}} = TradeRepublicClient.fetch(session, nil, :accounts)
      assert incomes.depot == %{external_id: "1234567890", display_id: "1234567890"}

      # TR-INTEREST-LOST has no readable detail and is left for the next sync.
      assert [current, dividend, old] = incomes.items

      assert current.external_id == "TR-INTEREST"
      assert current.kind == "interest"
      assert current.received_on == "2026-12-01"
      assert Decimal.equal?(current.gross_eur, "1.82")
      assert Decimal.equal?(current.tax_withheld_eur, "0.48")

      assert dividend.external_id == "TR-DIVIDEND"
      assert dividend.kind == "dividend"
      assert dividend.isin == "DE0007164600"
      assert dividend.received_on == "2026-11-05"
      assert Decimal.equal?(dividend.gross_eur, "14.68")
      assert Decimal.equal?(dividend.tax_withheld_eur, "2.34")

      assert old.external_id == "TR-INTEREST-OLD"
      assert Decimal.equal?(old.gross_eur, "18.50")
      assert Decimal.equal?(old.tax_withheld_eur, "4.88")
    end
  end

  describe "timeline detail dump" do
    @tag :tmp_dir
    test "writes redacted sample details when a dump dir is configured", %{
      bypass: bypass,
      tmp_dir: dir
    } do
      Application.put_env(
        :finance,
        :trade_republic,
        Keyword.put(Application.get_env(:finance, :trade_republic), :dump_dir, dir)
      )

      expect_confirmed_login(bypass)
      session = %{process_id: "process-1", required_action: nil, cookies: %{}}

      # A failing detail subscription does not abort the sync.
      assert {:ok, %{ledger: _}} = TradeRepublicClient.fetch(session, nil, :accounts)

      assert [file] = Path.wildcard(Path.join(dir, "trade_republic_details-*.json"))
      dump = file |> File.read!() |> Jason.decode!()

      assert dump["event_type_counts"]["ORDER_EXECUTED"] == 2

      samples = Map.new(dump["samples"], &{&1["event"]["id"], &1["detail"]})

      # Canceled events are not sampled.
      assert Map.keys(samples) |> Enum.sort() ==
               [
                 "TR-BUY",
                 "TR-DEPOSIT",
                 "TR-DIVIDEND",
                 "TR-INTEREST",
                 "TR-INTEREST-LOST",
                 "TR-INTEREST-OLD",
                 "TR-ZERO"
               ]

      assert samples["TR-INTEREST-LOST"]["error"] =~ "subscription_timeout"

      texts =
        for section <- samples["TR-BUY"]["sections"],
            row <- section["data"],
            do: row["detail"]["text"]

      assert texts == ["<NUMBER>", "<IBAN>", "1"]
    end
  end

  defp expect_confirmed_login(bypass) do
    Bypass.expect_once(bypass, "GET", "/api/v2/auth/web/login/processes/process-1", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("set-cookie", "tr_session=session-1; Path=/; Secure")
      |> json(%{"status" => "CONFIRMED"})
    end)

    Bypass.expect_once(bypass, "GET", "/api/v1/auth/web/session", fn conn ->
      assert Plug.Conn.get_req_header(conn, "cookie") == ["tr_session=session-1"]

      conn
      |> Plug.Conn.put_resp_header("set-cookie", "tr_session=session-2; Path=/; Secure")
      |> json(%{})
    end)

    Bypass.expect_once(bypass, "GET", "/api/v2/auth/account", fn conn ->
      assert Plug.Conn.get_req_header(conn, "cookie") == ["tr_session=session-2"]

      json(conn, %{
        "securitiesAccountNumber" => "1234567890",
        "cashAccount" => %{"iban" => "DE89370400440532013000"}
      })
    end)
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(conn.status || 200, Jason.encode!(body))
  end
end
