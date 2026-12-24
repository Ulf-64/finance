defmodule Finance.Banking.HanseaticClientTest do
  use ExUnit.Case, async: false

  alias Finance.Banking.HanseaticClient

  @login_id "0123456789"
  @savings_iban "DE02120300000000202051"
  @savings_number "9876543210"

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :hanseatic)

    Application.put_env(:finance, :hanseatic,
      base_url: "http://localhost:#{bypass.port}",
      basic_auth: "Basic test-basic",
      client_id: "test-client",
      client_secret: "test-secret",
      user_agent: "test-agent"
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:finance, :hanseatic, previous)
      else
        Application.delete_env(:finance, :hanseatic)
      end
    end)

    %{bypass: bypass}
  end

  describe "login/2" do
    test "maps a rejected login to invalid credentials", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/token", fn conn ->
        conn
        |> Plug.Conn.put_status(400)
        |> json(%{"error_code" => "Provided Authorization Grant is invalid"})
      end)

      assert {:error, {:hanseatic, :token, :invalid_credentials}} =
               HanseaticClient.login(@login_id, "wrong")
    end

    test "logs the cause when the bank is unreachable", %{bypass: bypass} do
      Bypass.down(bypass)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, {:hanseatic, :http, %Req.TransportError{reason: :econnrefused}}} =
                   HanseaticClient.login(@login_id, "secret")
        end)

      assert log =~ "Hanseatic request POST /token failed: connection refused"
      refute log =~ "secret"
    end

    test "returns a session with the SCA type from the id token", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/token", fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Basic test-basic"]
        assert [device | _] = Plug.Conn.get_req_header(conn, "devicetoken")
        assert String.starts_with?(device, "devicetoken_")

        {:ok, body, conn} = Plug.Conn.read_body(conn)
        params = URI.decode_query(body)
        assert params["grant_type"] == "hbSCACustomPassword"
        assert params["loginId"] == @login_id
        assert params["password"] == "secret"

        json(conn, %{"id_token" => id_token(%{"sca_id" => "sca-sms", "sca_type" => "SMS"})})
      end)

      assert {:ok, session} = HanseaticClient.login(@login_id, "secret")
      assert session.sca_type == "sms"
      assert session.sca_id == "sca-sms"
      assert session.password == "secret"
    end
  end

  describe "fetch/3 with an SMS code" do
    test "posts the one-time code and maps the accounts and bookings", %{bypass: bypass} do
      expect_sms_login(bypass)

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer access-after-code"]
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert Jason.decode!(body) == %{"initiator" => "MHB", "language" => "de"}
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer access-after-code"]
        assert conn.query_params["skipCache"] == "false"

        json(conn, %{
          "accounts" => %{
            "savingsAccounts" => [
              %{
                "accountNumber" => @savings_number,
                "iban" => @savings_iban,
                "productType" => "saving",
                "productLabel" => "Sparkonto",
                "saldo" => "100.00"
              }
            ]
          }
        })
      end)

      Bypass.expect_once(
        bypass,
        "GET",
        "/transaction/1.0/transactionsEnriched/#{@savings_number}",
        fn conn ->
          assert conn.query_params == %{
                   "page" => "1",
                   "withReservations" => "true",
                   "withEnrichments" => "true"
                 }

          json(conn, %{
            "transactions" => [
              %{
                "transactionDate" => "2026-11-10T12:00:00",
                "bookingDate" => "2026-11-10",
                "amount" => "-12.34",
                "description" => "Wocheneinkauf",
                "recipientName" => "REWE",
                "recipientIban" => "DE89370400440532013000",
                "booked" => true,
                "creditDebitKeyPhraseCompatible" => "Kartenzahlung"
              },
              %{
                "transactionDate" => "2026-11-09",
                "amount" => "500.00",
                "description" => "Sparrate",
                "booked" => false
              }
            ],
            "more" => false
          })
        end
      )

      assert {:ok, session} = HanseaticClient.login(@login_id, "secret")
      assert {:ok, %{ledger: ledger}} = HanseaticClient.fetch(session, "123456", :accounts)

      assert ledger["bank_name"] == "Hanseatic Bank"
      assert ledger["blz"] == "20120700"

      assert [account] = ledger["accounts"]
      assert account["kind"] == "sepa"
      assert account["iban"] == @savings_iban
      assert account["accountnumber"] == @savings_number
      assert account["type_label"] == "Sparkonto"
      assert account["balance"]["amount"] == "100.00"

      assert [booked, pending] = account["transactions"]

      assert booked["status"] == "BOOK"
      assert booked["booking_date"] == "2026-11-10"
      assert booked["value_date"] == "2026-11-10"
      assert booked["amount"] == "-12.34"
      assert booked["payee"] == "REWE"
      assert booked["purpose"] == "Wocheneinkauf"
      assert booked["transaction_type"] == "Kartenzahlung"
      assert String.starts_with?(booked["external_id"], "hanseatic:")

      assert pending["status"] == "PDNG"
      assert pending["booking_date"] == "2026-11-09"
      assert pending["payee"] == "Sparrate"
      assert pending["amount"] == "500.00"
    end

    test "requires a code for SMS authentication" do
      session = %{
        login_id: @login_id,
        password: "secret",
        sca_id: "sca-sms",
        sca_type: "sms"
      }

      assert {:error, {:hanseatic, :sca, :code_required}} =
               HanseaticClient.fetch(session, "", :accounts)
    end
  end

  describe "fetch/3 with the Secure App" do
    test "returns the pending session and completes after the approval", %{bypass: bypass} do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      Bypass.expect(bypass, "POST", "/token", fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        params = URI.decode_query(body)

        case params["grant_type"] do
          "client_credentials" ->
            assert Plug.Conn.get_req_header(conn, "authorization") == []
            assert params["client_id"] == "test-client"
            assert params["client_secret"] == "test-secret"
            json(conn, %{"access_token" => "open-token"})

          "hbSCACustomPassword" ->
            if Plug.Conn.get_req_header(conn, "devicetoken") == ["device-from-app"] do
              assert params["password"] == "secret"
              json(conn, %{"access_token" => "access-app"})
            else
              json(conn, %{
                "id_token" => id_token(%{"sca_id" => "sca-app", "sca_type" => "APP"})
              })
            end
        end
      end)

      Bypass.expect(
        bypass,
        "GET",
        "/openScaBroker/1.0/customer/#{@login_id}/status/sca-app",
        fn conn ->
          assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer open-token"]

          call = Agent.get_and_update(counter, fn count -> {count, count + 1} end)

          body =
            case call do
              0 ->
                %{"status" => "pending"}

              _ ->
                %{"status" => "complete", "resultData" => %{"DEVICETOKEN" => "device-from-app"}}
            end

          json(conn, body)
        end
      )

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer access-app"]
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer access-app"]

        json(conn, %{
          "accounts" => %{
            "overnightAccounts" => [%{"productType" => "overnight", "saldo" => "42.00"}]
          }
        })
      end)

      assert {:ok, session} = HanseaticClient.login(@login_id, "secret")
      assert session.sca_type == "app"

      assert {:error, {:approval_pending, pending}} =
               HanseaticClient.fetch(session, nil, :accounts)

      assert pending.password == "secret"
      assert pending.sca_id == "sca-app"

      assert {:ok, %{ledger: ledger}} = HanseaticClient.fetch(pending, nil, :accounts)

      assert [account] = ledger["accounts"]
      assert account["kind"] == "sepa"
      assert account["type_label"] == "Tagesgeld"
      assert account["balance"]["amount"] == "42.00"
      assert account["transactions"] == []
    end
  end

  describe "fetch/3 transaction sources" do
    test "reads standard accounts and Worldline cards", %{bypass: bypass} do
      session = %{login_id: @login_id, access_token: "access"}

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        json(conn, %{
          "accounts" => %{
            "creditAccounts" => [
              %{
                "accountNumber" => "4111111111111111",
                "iban" => "DE00123456780000000001",
                "productType" => "creditCard",
                "productLabel" => "GenialCard",
                "isWorldlineAccount" => true,
                "creditcard" => %{"status" => "active"},
                "saldo" => "-50.00"
              }
            ],
            "savingsAccounts" => [
              %{
                "accountNumber" => @savings_number,
                "iban" => @savings_iban,
                "productType" => "saving",
                "productLabel" => "Sparkonto",
                "saldo" => "100.00"
              }
            ]
          }
        })
      end)

      Bypass.expect_once(
        bypass,
        "GET",
        "/transaction/1.0/transactionsEnriched/#{@savings_number}",
        fn conn ->
          json(conn, %{
            "transactions" => [
              %{
                "transactionDate" => "2026-11-09",
                "amount" => "250.00",
                "description" => "Zinsgutschrift",
                "booked" => true
              }
            ],
            "more" => false
          })
        end
      )

      Bypass.expect_once(
        bypass,
        "GET",
        "/account/1.0/transactions/DE00123456780000000001",
        fn conn ->
          assert conn.query_params["page"] == "0"
          assert conn.query_params["withPending"] == "true"

          json(conn, %{
            "pending" => %{
              "items" => [
                %{
                  "transactionDate" => "2026-11-11T08:00:00",
                  "amount" => "-5.00",
                  "description" => "Ausstehend",
                  "recipientName" => "Shop",
                  "booked" => false
                }
              ]
            },
            "booked" => %{
              "items" => [
                %{
                  "transactionDate" => "2026-11-10T18:30:00",
                  "bookingDate" => "2026-11-10",
                  "amount" => "-50.00",
                  "description" => "Buchung",
                  "recipientName" => "Online",
                  "booked" => true,
                  "creditDebitKeyPhraseCompatible" => "Kartenzahlung"
                }
              ],
              "more" => false
            }
          })
        end
      )

      Bypass.expect_once(
        bypass,
        "GET",
        "/account/1.0/balance/DE00123456780000000001",
        fn conn ->
          assert conn.query_params["initiator"] == "MHB"
          json(conn, %{"accountBalance" => "-55.00"})
        end
      )

      assert {:ok, %{ledger: ledger}} = HanseaticClient.fetch(session, nil, :accounts)
      assert length(ledger["accounts"]) == 2

      card = Enum.find(ledger["accounts"], &(&1["iban"] == "DE00123456780000000001"))
      assert card["kind"] == "credit_card"
      assert card["type_label"] == "GenialCard"
      assert card["balance"]["amount"] == "-55.00"

      assert [pending, booked] = card["transactions"]
      assert pending["status"] == "PDNG"
      assert pending["payee"] == "Shop"
      assert booked["status"] == "BOOK"
      assert booked["booking_date"] == "2026-11-10"
      assert booked["transaction_type"] == "Kartenzahlung"

      savings = Enum.find(ledger["accounts"], &(&1["iban"] == @savings_iban))
      assert savings["kind"] == "sepa"
      assert savings["type_label"] == "Sparkonto"
      assert savings["balance"]["amount"] == "100.00"

      assert [interest] = savings["transactions"]
      assert interest["status"] == "BOOK"
      assert interest["payee"] == "Zinsgutschrift"
      assert interest["amount"] == "250.00"
    end
  end

  describe "fetch/3 credit card bookings" do
    # Shape of a live GenialCard response: German dates in `date` and
    # `transactionDate`, no `bookingDate`, numeric amount and balance.
    test "reads German booking dates", %{bypass: bypass} do
      session = %{login_id: @login_id, access_token: "access"}

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        json(conn, %{
          "accounts" => %{
            "creditAccounts" => [
              %{
                "accountNumber" => "4111111111111111",
                "iban" => "DE00123456780000000001",
                "productType" => "Kreditkarte",
                "productLabel" => "GenialCard",
                "creditcard" => %{"status" => "active"},
                "saldo" => -120
              }
            ]
          }
        })
      end)

      Bypass.expect_once(
        bypass,
        "GET",
        "/transaction/1.0/transactionsEnriched/4111111111111111",
        fn conn ->
          json(conn, %{
            "transactions" => [
              %{
                "date" => "18.12.2026",
                "transactionDate" => "16.12.2026",
                "transactionDateTime" => "2026-12-16T19:42:00+01:00",
                "amount" => -42.5,
                "booked" => true,
                "description" => "Onlineshop",
                "recipientName" => "Shop GmbH",
                "creditDebitKeyPhraseCompatible" => "Kartenzahlung"
              }
            ],
            "more" => false,
            "moreWithSCA" => false
          })
        end
      )

      assert {:ok, %{ledger: ledger}} = HanseaticClient.fetch(session, nil, :accounts)
      assert [card] = ledger["accounts"]
      assert card["kind"] == "credit_card"
      assert card["balance"]["amount"] == "-120"

      assert [booking] = card["transactions"]
      assert booking["booking_date"] == "2026-12-18"
      assert booking["value_date"] == "2026-12-16"
      assert booking["amount"] == "-42.50"
      assert booking["payee"] == "Shop GmbH"
    end
  end

  describe "fetch/3 account lists" do
    # The field names are undocumented: a credit card under a list name the
    # client does not know must still become an account.
    test "reads accounts from any list in the customer data", %{bypass: bypass} do
      session = %{login_id: @login_id, access_token: "access"}

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        json(conn, %{
          "accounts" => %{
            "creditCardAccounts" => [
              %{
                "accountNumber" => "4111111111111111",
                "productType" => "creditCard",
                "productLabel" => "GenialCard",
                "saldo" => "-12.00"
              }
            ],
            "creditAccounts" => [],
            "hasDepot" => false
          }
        })
      end)

      Bypass.expect_once(
        bypass,
        "GET",
        "/transaction/1.0/transactionsEnriched/4111111111111111",
        fn conn -> json(conn, %{"transactions" => [], "more" => false}) end
      )

      assert {:ok, %{ledger: ledger}} = HanseaticClient.fetch(session, nil, :accounts)
      assert [card] = ledger["accounts"]
      assert card["kind"] == "credit_card"
      assert card["type_label"] == "GenialCard"
      assert card["balance"]["amount"] == "-12.00"
    end

    test "reports the lists when no account is found", %{bypass: bypass} do
      session = %{login_id: @login_id, access_token: "access"}

      Bypass.expect_once(bypass, "POST", "/customerinfo/1.0/initCustomer", fn conn ->
        json(conn, %{"ok" => true})
      end)

      Bypass.expect_once(bypass, "GET", "/customerinfo/1.0/customerData", fn conn ->
        json(conn, %{"accounts" => %{"creditAccounts" => [], "cards" => %{"count" => 1}}})
      end)

      assert {:error, {:hanseatic, :customer_data, {:no_accounts, ["cards", "creditAccounts"]}}} =
               HanseaticClient.fetch(session, nil, :accounts)
    end
  end

  defp expect_sms_login(bypass) do
    Bypass.expect(bypass, "POST", "/token", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)

      if params["otp"] do
        assert params["loginId"] == @login_id
        assert params["scaId"] == "sca-sms"
        json(conn, %{"access_token" => "access-after-code"})
      else
        assert params["loginId"] == @login_id
        assert params["password"] == "secret"

        json(conn, %{"id_token" => id_token(%{"sca_id" => "sca-sms", "sca_type" => "SMS"})})
      end
    end)
  end

  defp id_token(payload) do
    encoded = payload |> Jason.encode!() |> Base.url_encode64(padding: false)
    "header." <> encoded <> ".signature"
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(conn.status || 200, Jason.encode!(body))
  end
end
