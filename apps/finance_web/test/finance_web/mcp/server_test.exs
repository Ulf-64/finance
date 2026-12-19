defmodule FinanceWeb.MCP.ServerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts

  setup do
    user = user_fixture()
    {token, _} = Accounts.create_mcp_token(user)
    %{user: user, scope: user_scope_fixture(user), token: token}
  end

  # Sends one JSON-RPC message to /mcp and returns the conn.
  defp rpc(conn, token, body, session_id \\ nil) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json, text/event-stream")
    |> then(&if(session_id, do: put_req_header(&1, "mcp-session-id", session_id), else: &1))
    |> post("/mcp", Jason.encode!(body))
  end

  # Runs the MCP handshake and returns the session id.
  defp initialize(token) do
    conn =
      rpc(build_conn(), token, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: "2025-06-18",
          capabilities: %{},
          clientInfo: %{name: "test", version: "1.0"}
        }
      })

    assert conn.status == 200
    [session_id] = get_resp_header(conn, "mcp-session-id")

    rpc(build_conn(), token, %{jsonrpc: "2.0", method: "notifications/initialized"}, session_id)
    session_id
  end

  # Calls a tool and returns the decoded JSON payload of its first content block.
  defp call_tool(token, name, args \\ %{}) do
    session_id = initialize(token)

    conn =
      rpc(
        build_conn(),
        token,
        %{jsonrpc: "2.0", id: 2, method: "tools/call", params: %{name: name, arguments: args}},
        session_id
      )

    assert conn.status == 200
    %{"result" => result} = decode(conn.resp_body)
    result
  end

  defp payload(%{"content" => [%{"text" => text} | _]}), do: Jason.decode!(text)

  # Responses come either as plain JSON or as a single SSE event.
  defp decode(body) do
    case Regex.run(~r/^data: (.+)$/m, body) do
      [_, json] -> Jason.decode!(json)
      nil -> Jason.decode!(body)
    end
  end

  describe "authentication" do
    test "rejects requests without a token", %{conn: conn} do
      conn = conn |> put_req_header("content-type", "application/json") |> post("/mcp", "{}")
      assert conn.status == 401
    end

    test "rejects an unknown token", %{conn: conn} do
      assert rpc(conn, "bogus", %{}).status == 401
    end

    test "rejects a revoked token", %{conn: conn, user: user, token: token} do
      [mcp_token] = Accounts.list_mcp_tokens(user)
      Accounts.delete_mcp_token(user, mcp_token.id)
      assert rpc(conn, token, %{}).status == 401
    end
  end

  test "lists all read-only tools", %{token: token} do
    session_id = initialize(token)
    conn = rpc(build_conn(), token, %{jsonrpc: "2.0", id: 2, method: "tools/list"}, session_id)

    names = conn.resp_body |> decode() |> get_in(["result", "tools"]) |> Enum.map(& &1["name"])

    assert Enum.sort(names) ==
             ~w(list_accounts list_categories list_rules list_subscriptions search_transactions
                spending_summary test_rule uncategorized_transactions)
  end

  describe "search_transactions" do
    test "filters by text and date and returns only the caller's data",
         %{scope: scope, token: token} do
      transaction_fixture(scope, %{payee: "REWE Markt", booking_date: ~D[2026-03-02]})
      transaction_fixture(scope, %{payee: "REWE Markt", booking_date: ~D[2025-03-02]})
      transaction_fixture(scope, %{payee: "Aral", booking_date: ~D[2026-03-03]})

      other = user_scope_fixture()
      transaction_fixture(other, %{payee: "REWE Markt", booking_date: ~D[2026-03-04]})

      %{"transactions" => rows} =
        token
        |> call_tool("search_transactions", %{search: "rewe", from: "2026-01-01"})
        |> payload()

      assert [%{"payee" => "REWE Markt", "booking_date" => "2026-03-02", "amount" => "-42.50"}] =
               rows
    end

    test "reports an invalid date as tool error", %{token: token} do
      assert %{"isError" => true} = call_tool(token, "search_transactions", %{from: "03/2026"})
    end
  end

  test "spending_summary sums expenses per category", %{scope: scope, token: token} do
    group = group_fixture(scope, "Lebensmittel")
    t = transaction_fixture(scope, %{amount: "-30.00", booking_date: ~D[2026-02-10]})
    Finance.Transactions.assign_group(t, group, "manual")
    transaction_fixture(scope, %{amount: "1000.00", booking_date: ~D[2026-02-01]})

    result =
      token
      |> call_tool("spending_summary", %{from: "2026-02-01", to: "2026-02-28"})
      |> payload()

    assert result["income_total"] == "1000.00"
    assert result["expenses_total"] == "30.00"
    assert result["expenses_by_category"] == [%{"category" => "Lebensmittel", "total" => "30.00"}]
    assert [%{"month" => "2026-02-01", "net" => "970.00"}] = result["monthly_cashflow"]
  end

  describe "test_rule" do
    test "counts matching transactions", %{scope: scope, token: token} do
      transaction_fixture(scope, %{payee: "EDEKA Center"})
      transaction_fixture(scope, %{payee: "Aral"})

      result = token |> call_tool("test_rule", %{expression: "payee:*EDEKA*"}) |> payload()

      assert result["match_count"] == 1
      assert [%{"payee" => "EDEKA Center"}] = result["sample"]
    end

    test "reports a parse error as tool error", %{token: token} do
      assert %{"isError" => true} = call_tool(token, "test_rule", %{expression: "payee:(("})
    end
  end

  test "list_accounts, list_categories, list_rules and list_subscriptions answer",
       %{scope: scope, token: token} do
    {:ok, _} = Accounts.create_account(scope, %{name: "Giro", iban: "DE02120300000000202051"})
    group_fixture(scope, "Lebensmittel")

    assert [%{"name" => "Giro"}] = token |> call_tool("list_accounts") |> payload()

    assert Enum.any?(
             token |> call_tool("list_categories") |> payload(),
             &(&1["name"] == "Lebensmittel")
           )

    assert is_list(token |> call_tool("list_rules") |> payload())
    assert is_list(token |> call_tool("list_subscriptions") |> payload())
  end

  test "uncategorized_transactions lists the Sonstiges bucket", %{scope: scope, token: token} do
    sonstiges = group_fixture(scope, "Sonstiges")
    t = transaction_fixture(scope, %{payee: "Unbekannt"})
    Finance.Transactions.assign_group(t, sonstiges, "auto")

    result = token |> call_tool("uncategorized_transactions") |> payload()

    assert result["total"] == 1
    assert [%{"payee" => "Unbekannt", "category" => "Sonstiges"}] = result["transactions"]
  end
end
