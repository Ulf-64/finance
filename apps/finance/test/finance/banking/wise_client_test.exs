defmodule Finance.Banking.WiseClientTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Finance.Banking.WiseClient

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :wise)

    Application.put_env(:finance, :wise,
      api_token: "token-123",
      base_url: "http://localhost:#{bypass.port}/2026Q4"
    )

    on_exit(fn -> Application.put_env(:finance, :wise, previous) end)

    %{bypass: bypass}
  end

  test "lists profiles with the bearer token", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/2026Q4/profiles", fn conn ->
      assert ["Bearer token-123"] = Plug.Conn.get_req_header(conn, "authorization")
      json(conn, [%{"id" => 1, "type" => "PERSONAL"}])
    end)

    assert {:ok, [%{"id" => 1}]} = WiseClient.list_profiles()
  end

  test "lists balances with the types parameter", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/2026Q4/profiles/42/balances", fn conn ->
      assert %{"types" => "STANDARD,SAVINGS"} = URI.decode_query(conn.query_string)
      json(conn, [%{"id" => 7, "currency" => "EUR"}])
    end)

    assert {:ok, [%{"id" => 7}]} = WiseClient.list_balances(42, ["STANDARD", "SAVINGS"])
  end

  test "builds the balance statement query", %{bypass: bypass} do
    Bypass.expect_once(
      bypass,
      "GET",
      "/2026Q4/profiles/42/balance-statements/7/statement.json",
      fn conn ->
        query = URI.decode_query(conn.query_string)

        assert query["currency"] == "EUR"
        assert query["intervalStart"] == "2026-11-01T00:00:00Z"
        assert query["intervalEnd"] == "2026-11-21T23:59:59Z"
        assert query["type"] == "COMPACT"
        refute Map.has_key?(query, "statementLocale")

        json(conn, %{"accountHolder" => %{"name" => "Jane Doe"}})
      end
    )

    assert {:ok, %{"accountHolder" => %{"name" => "Jane Doe"}}} =
             WiseClient.balance_statement(42, 7,
               currency: "EUR",
               interval_start: ~U[2026-11-01 00:00:00Z],
               interval_end: ~U[2026-11-21 23:59:59Z],
               type: "COMPACT"
             )
  end

  test "rejects a statement without the required currency" do
    assert {:error, {:missing_param, :currency}} =
             WiseClient.balance_statement(42, 7,
               interval_start: "2026-11-01T00:00:00Z",
               interval_end: "2026-11-21T23:59:59Z"
             )
  end

  test "creates a recipient", %{bypass: bypass} do
    Bypass.expect_once(bypass, "POST", "/2026Q4/accounts", fn conn ->
      assert ["application/json"] = Plug.Conn.get_req_header(conn, "content-type")

      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert %{"currency" => "EUR", "details" => %{"iban" => "DE89370400440532013000"}} =
               Jason.decode!(body)

      json(conn, %{"id" => 99})
    end)

    assert {:ok, %{"id" => 99}} =
             WiseClient.create_recipient(%{
               "currency" => "EUR",
               "profile" => 42,
               "details" => %{"iban" => "DE89370400440532013000"}
             })
  end

  test "creates a quote", %{bypass: bypass} do
    Bypass.expect_once(bypass, "POST", "/2026Q4/profiles/42/quotes", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert %{"sourceCurrency" => "EUR", "targetCurrency" => "USD", "sourceAmount" => 100.0} =
               Jason.decode!(body)

      json(conn, %{"id" => "quote-1"})
    end)

    assert {:ok, %{"id" => "quote-1"}} =
             WiseClient.create_quote(42, %{
               "sourceCurrency" => "EUR",
               "targetCurrency" => "USD",
               "sourceAmount" => 100.0
             })
  end

  test "creates and funds a transfer", %{bypass: bypass} do
    Bypass.expect_once(bypass, "POST", "/2026Q4/transfers", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert %{"targetAccount" => 99, "quoteUuid" => "quote-1", "customerTransactionId" => "tx-1"} =
               Jason.decode!(body)

      json(conn, %{"id" => 555, "status" => "incoming_payment_waiting"})
    end)

    Bypass.expect_once(bypass, "POST", "/2026Q4/profiles/42/transfers/555/payments", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"type" => "BALANCE"} = Jason.decode!(body)
      json(conn, %{"status" => "COMPLETED"})
    end)

    assert {:ok, %{"id" => 555}} =
             WiseClient.create_transfer(%{
               "targetAccount" => 99,
               "quoteUuid" => "quote-1",
               "customerTransactionId" => "tx-1"
             })

    assert {:ok, %{"status" => "COMPLETED"}} = WiseClient.fund_transfer(42, 555)
  end

  test "cancels a transfer with PUT", %{bypass: bypass} do
    Bypass.expect_once(bypass, "PUT", "/2026Q4/transfers/555/cancel", fn conn ->
      json(conn, %{"status" => "cancelled"})
    end)

    assert {:ok, %{"status" => "cancelled"}} = WiseClient.cancel_transfer(555)
  end

  test "passes the rate filters", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/2026Q4/rates", fn conn ->
      assert %{"source" => "EUR", "target" => "USD", "group" => "day"} =
               URI.decode_query(conn.query_string)

      json(conn, [%{"rate" => 1.08}])
    end)

    assert {:ok, [%{"rate" => 1.08}]} =
             WiseClient.rates(source: "EUR", target: "USD", group: "day")
  end

  test "maps API errors", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/2026Q4/me", fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(401, Jason.encode!(%{"errors" => [%{"message" => "Unauthorized"}]}))
    end)

    capture_log(fn ->
      assert {:error, {:wise, 401, "Unauthorized"}} = WiseClient.me()
    end)
  end

  test "requires a token before sending a request" do
    Application.put_env(:finance, :wise, api_token: nil, base_url: "https://wise.invalid/2026Q4")

    assert {:error, :missing_token} = WiseClient.list_profiles()
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(200, Jason.encode!(body))
  end
end
