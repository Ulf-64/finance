defmodule FinanceWeb.MCP.ServerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.AccountsFixtures
  import Finance.DepotsFixtures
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
    %{"result" => result} = call_raw(token, name, args)
    result
  end

  # Calls a tool and returns the whole decoded JSON-RPC response.
  defp call_raw(token, name, args) do
    session_id = initialize(token)

    conn =
      rpc(
        build_conn(),
        token,
        %{jsonrpc: "2.0", id: 2, method: "tools/call", params: %{name: name, arguments: args}},
        session_id
      )

    assert conn.status == 200
    decode(conn.resp_body)
  end

  defp tool_names(token) do
    session_id = initialize(token)
    conn = rpc(build_conn(), token, %{jsonrpc: "2.0", id: 2, method: "tools/list"}, session_id)
    conn.resp_body |> decode() |> get_in(["result", "tools"]) |> Enum.map(& &1["name"])
  end

  defp write_token(user) do
    {token, _} = Accounts.create_mcp_token(user, write: true)
    token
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

  @read_tools ~w(account_balance_history anomalies budget_status compare_periods list_accounts
                 list_categories list_rules list_subscriptions liquidity_forecast net_worth
                 portfolio_performance portfolio_summary search_transactions simulate_sale spending_summary
                 spending_total tax_overview test_rule top_counterparties uncategorized_transactions)
  @write_tools ~w(add_tags create_category create_rule delete_category merge_categories
                  set_category set_merchant_icon set_note update_category)

  test "a read-only token lists only the read-only tools", %{token: token} do
    assert Enum.sort(tool_names(token)) == Enum.sort(@read_tools)
  end

  test "a write token also lists the tools that change data", %{user: user} do
    assert Enum.sort(tool_names(write_token(user))) == Enum.sort(@read_tools ++ @write_tools)
  end

  test "a read-only token cannot call a write tool", %{scope: scope, token: token} do
    transaction = transaction_fixture(scope, %{payee: "REWE"})
    group = group_fixture(scope, "Lebensmittel")

    response =
      call_raw(token, "set_category", %{transaction_id: transaction.id, category_id: group.id})

    assert response["error"] || get_in(response, ["result", "isError"])
    assert Finance.Transactions.get_transaction!(scope, transaction.id).group_id != group.id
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

  describe "spending_total" do
    test "sums all matches per currency without a row limit", %{scope: scope, token: token} do
      for _ <- 1..3, do: transaction_fixture(scope, %{payee: "Café Kaffeebar", amount: "-3.50"})
      transaction_fixture(scope, %{payee: "Café Kaffeebar", amount: "5.00"})
      transaction_fixture(scope, %{payee: "Aral", amount: "-60.00"})

      result = token |> call_tool("spending_total", %{search: "Kaffeebar"}) |> payload()

      assert result["totals"] == [
               %{
                 "currency" => "EUR",
                 "count" => 4,
                 "income" => "5.00",
                 "expenses" => "10.50",
                 "net" => "-5.50"
               }
             ]
    end
  end

  test "top_counterparties ranks by spend", %{scope: scope, token: token} do
    transaction_fixture(scope, %{payee: "Miete", amount: "-900.00", booking_date: ~D[2026-03-01]})
    transaction_fixture(scope, %{payee: "REWE", amount: "-40.00", booking_date: ~D[2026-03-02]})
    transaction_fixture(scope, %{payee: "REWE", amount: "-20.00", booking_date: ~D[2026-03-09]})

    result =
      token
      |> call_tool("top_counterparties", %{from: "2026-03-01", to: "2026-03-31"})
      |> payload()

    assert [
             %{"counterparty" => "Miete", "total" => "900.00", "count" => 1},
             %{"counterparty" => "REWE", "total" => "60.00", "count" => 2}
           ] = result["counterparties"]
  end

  test "compare_periods shows the change per category", %{scope: scope, token: token} do
    group = group_fixture(scope, "Lebensmittel")

    for {amount, date} <- [{"-100.00", ~D[2026-01-10]}, {"-160.00", ~D[2026-02-10]}] do
      t = transaction_fixture(scope, %{amount: amount, booking_date: date})
      Finance.Transactions.assign_group(t, group, "manual")
    end

    result =
      token
      |> call_tool("compare_periods", %{
        from_a: "2026-01-01",
        to_a: "2026-01-31",
        from_b: "2026-02-01",
        to_b: "2026-02-28"
      })
      |> payload()

    assert result["period_a"]["expenses_total"] == "100.00"
    assert result["period_b"]["expenses_total"] == "160.00"

    assert [%{"category" => "Lebensmittel", "a" => "100.00", "b" => "160.00", "delta" => "60.00"}] =
             result["expenses_by_category"]
  end

  test "portfolio_summary lists depots and positions", %{scope: scope, token: token} do
    depot = depot_fixture(scope, %{name: "Depot A"})
    holding_fixture(depot, %{current_price: "100", purchase_price: "80", fx_rate_eur: "1"})

    result = token |> call_tool("portfolio_summary") |> payload()

    assert [%{"name" => "Depot A", "holdings" => [holding]}] = result["depots"]
    assert holding["name"] == "SAP SE"
    assert holding["value_eur"] == "1000.00"
    assert holding["profit"] == "200.00"
  end

  describe "portfolio_performance" do
    setup do
      on_exit(fn ->
        Application.delete_env(:finance, :price_stub_history)
        Application.delete_env(:finance, :price_stub_search)
      end)
    end

    test "compares the depot with the S&P 500 in EUR", %{scope: scope, token: token} do
      depot = depot_fixture(scope)
      holding_fixture(depot, %{symbol: nil, isin: "DE0000000001", current_price: "110"})

      closes = fn pairs -> Enum.map(pairs, fn {d, v} -> {d, Decimal.new(v)} end) end

      Application.put_env(:finance, :price_stub_history, %{
        "AAA.DE" => %{
          currency: "EUR",
          closes: closes.([{~D[2025-12-31], "100"}, {~D[2026-12-17], "110"}])
        },
        "^GSPC" => %{
          currency: "USD",
          closes: closes.([{~D[2025-12-31], "1000"}, {~D[2026-12-17], "1050"}])
        },
        "USDEUR=X" => %{
          currency: "EUR",
          closes: closes.([{~D[2025-12-31], "0.85"}, {~D[2026-12-17], "0.90"}])
        }
      })

      Application.put_env(:finance, :price_stub_search, %{"DE0000000001" => ["AAA.DE"]})

      result =
        token
        |> call_tool("portfolio_performance", %{from: "2026-01-01", to: "2026-12-23"})
        |> payload()

      assert result["as_of"] == "2026-12-17"
      assert result["portfolio"]["return_pct"] == "10.00"
      assert result["benchmark"]["symbol"] == "^GSPC"
      assert result["benchmark"]["return_pct"] == "11.18"
      assert result["difference_pct"] == "-1.18"
    end

    test "reports a benchmark without data", %{token: token} do
      assert %{"isError" => true} =
               call_tool(token, "portfolio_performance", %{benchmark: "^NOPE"})
    end
  end

  test "liquidity_forecast projects from the opening balance", %{scope: scope, token: token} do
    {:ok, _} = Accounts.create_account(scope, %{name: "Giro", balance: "1500"})

    result = token |> call_tool("liquidity_forecast", %{horizon_days: 14}) |> payload()

    assert result["opening_balance"] == "1500.00"
    assert result["start_date"] == Date.to_iso8601(Date.utc_today())
    assert %{"balance" => _, "date" => _} = result["low_point"]
  end

  test "budget_status reports spend and what is left", %{scope: scope, token: token} do
    group = group_fixture(scope, "Lebensmittel")
    {:ok, group} = Finance.Transactions.update_group(group, %{budget_amount: "300"})
    t = transaction_fixture(scope, %{amount: "-75.00", booking_date: Date.utc_today()})
    Finance.Transactions.assign_group(t, group, "manual")

    assert [budget] = token |> call_tool("budget_status") |> payload()
    assert budget["category"] == "Lebensmittel"
    assert budget["budget"] == "300.00"
    assert budget["spent"] == "75.00"
    assert budget["left"] == "225.00"
    assert budget["progress_pct"] == 25.0
  end

  test "tax_overview answers for a year", %{token: token} do
    result = token |> call_tool("tax_overview", %{year: 2026}) |> payload()

    assert result["year"] == 2026
    assert is_binary(result["allowance"])
    assert result["depots"] == []
  end

  describe "simulate_sale" do
    setup %{scope: scope} do
      depot = depot_fixture(scope, %{name: "Depot A"})

      holding =
        holding_fixture(depot, %{
          name: "Symrise AG",
          isin: "DE000SYM9999",
          wkn: "SYM999",
          current_price: "100",
          purchase_price: "80"
        })

      %{depot: depot, holding: holding}
    end

    test "sells the whole position by default", %{token: token} do
      result = token |> call_tool("simulate_sale", %{security: "DE000SYM9999"}) |> payload()

      assert result["name"] == "Symrise AG"
      assert result["proceeds_eur"] == "1000.00"
      assert result["gain_eur"] == "200.00"
      assert result["cost_basis"] =~ "estimated"
      # A 200 EUR gain stays inside the Sparer-Pauschbetrag.
      assert result["extra_tax"] == "0.00"
    end

    test "a price override above the allowance adds tax", %{token: token} do
      result =
        token
        |> call_tool("simulate_sale", %{security: "DE000SYM9999", quantity: 10, price: 500})
        |> payload()

      # Gain 10 × (500 − 80) = 4,200; taxable 3,200 → 800 + 44 Soli.
      assert result["gain_eur"] == "4200.00"
      assert result["extra_tax"] == "844.00"
    end

    test "fees reduce the proceeds and the gain", %{token: token} do
      result =
        token
        |> call_tool("simulate_sale", %{security: "DE000SYM9999", quantity: 10, fees: 10})
        |> payload()

      assert result["fees"] == "10.00"
      assert result["fees_source"] == "entered"
      assert result["proceeds_eur"] == "990.00"
    end

    test "finds the position by WKN or part of its name", %{token: token} do
      for security <- ["sym999", "symrise"] do
        result = token |> call_tool("simulate_sale", %{security: security}) |> payload()
        assert result["isin"] == "DE000SYM9999"
      end
    end

    test "reports an unknown ISIN and a quantity above the position", %{token: token} do
      assert %{"isError" => true} = call_tool(token, "simulate_sale", %{security: "XX0000000000"})

      assert %{"isError" => true} =
               call_tool(token, "simulate_sale", %{security: "DE000SYM9999", quantity: 11})
    end

    test "asks for depot_id when several depots hold the ISIN", %{scope: scope, token: token} do
      other = depot_fixture(scope, %{name: "Depot B"})
      holding_fixture(other, %{isin: "DE000SYM9999", current_price: "100"})

      assert %{"isError" => true, "content" => [%{"text" => text}]} =
               call_tool(token, "simulate_sale", %{security: "DE000SYM9999"})

      assert text =~ "depot_id #{other.id}"

      result =
        token
        |> call_tool("simulate_sale", %{security: "DE000SYM9999", depot_id: other.id})
        |> payload()

      assert result["depot"] == "Depot B"
    end
  end

  test "net_worth returns today's value and the month-end series", %{scope: scope, token: token} do
    {:ok, account} =
      Accounts.create_account(scope, %{
        name: "Giro",
        balance: "500",
        balance_date: Date.utc_today()
      })

    transaction_fixture(scope, %{
      account_id: account.id,
      amount: "-20.00",
      booking_date: Date.utc_today()
    })

    result = token |> call_tool("net_worth", %{}) |> payload()

    assert %{"total" => "500.00", "accounts" => "500.00", "depots" => "0.00"} = result["current"]
    assert [_ | _] = result["month_end"]
    assert result["missing_currencies"] == []
  end

  test "account_balance_history returns month-end balances", %{scope: scope, token: token} do
    {:ok, account} = Accounts.create_account(scope, %{name: "Giro"})

    transaction_fixture(scope, %{
      account_id: account.id,
      amount: "100.00",
      booking_date: ~D[2026-01-15]
    })

    transaction_fixture(scope, %{
      account_id: account.id,
      amount: "-30.00",
      booking_date: ~D[2026-02-15]
    })

    result =
      token
      |> call_tool("account_balance_history", %{
        from: "2026-01-01",
        to: "2026-02-28",
        account_id: account.id
      })
      |> payload()

    assert [%{"account" => "Giro", "change" => "70.00", "month_end" => month_end}] =
             result["accounts"]

    assert Enum.map(month_end, & &1["date"]) == ["2026-01-31", "2026-02-28"]
  end

  test "anomalies answers with both lists", %{token: token} do
    result = token |> call_tool("anomalies") |> payload()
    assert result["categories"] == []
    assert result["bookings"] == []
  end

  describe "write tools" do
    setup %{user: user}, do: %{write_token: write_token(user)}

    test "set_category assigns a category manually",
         %{scope: scope, write_token: token} do
      transaction = transaction_fixture(scope, %{payee: "REWE"})
      group = group_fixture(scope, "Lebensmittel")

      result =
        token
        |> call_tool("set_category", %{transaction_id: transaction.id, category_id: group.id})
        |> payload()

      assert result["category"] == "Lebensmittel"
      updated = Finance.Transactions.get_transaction!(scope, transaction.id)
      assert updated.group_id == group.id
      assert updated.category_source == "manual"
    end

    test "set_category rejects another user's category", %{scope: scope, write_token: token} do
      transaction = transaction_fixture(scope, %{payee: "REWE"})
      foreign = group_fixture(user_scope_fixture(), "Fremd")

      assert %{"isError" => true} =
               call_tool(token, "set_category", %{
                 transaction_id: transaction.id,
                 category_id: foreign.id
               })
    end

    test "create_rule creates and applies a rule", %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Tanken")
      sonstiges = group_fixture(scope, "Sonstiges")
      t = transaction_fixture(scope, %{payee: "Aral Tankstelle"})
      Finance.Transactions.assign_group(t, sonstiges, "auto")

      result =
        token
        |> call_tool("create_rule", %{expression: "payee:*Aral*", category_id: group.id})
        |> payload()

      assert result["category"] == "Tanken"
      assert [%{expression: "payee:*Aral*"}] = Finance.Transactions.list_rules(scope)
    end

    test "create_rule reports an invalid rule as tool error", %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Tanken")

      assert %{"isError" => true} =
               call_tool(token, "create_rule", %{expression: "payee:((", category_id: group.id})
    end

    test "set_note and add_tags annotate a transaction", %{scope: scope, write_token: token} do
      transaction = transaction_fixture(scope, %{payee: "REWE"})

      call_tool(token, "set_note", %{transaction_id: transaction.id, note: "Grillabend"})

      result =
        token
        |> call_tool("add_tags", %{transaction_id: transaction.id, tags: ["urlaub", "bar"]})
        |> payload()

      assert result["notes"] == "Grillabend"
      assert result["tags"] == ["urlaub", "bar"]
    end

    test "create_category creates a category", %{scope: scope, write_token: token} do
      result = token |> call_tool("create_category", %{name: "Haustiere"}) |> payload()

      assert result["name"] == "Haustiere"
      assert Enum.any?(Finance.Transactions.list_groups(scope), &(&1.id == result["id"]))
    end

    test "create_category rejects a duplicate name", %{scope: scope, write_token: token} do
      group_fixture(scope, "Haustiere")

      assert %{"isError" => true} = call_tool(token, "create_category", %{name: "Haustiere"})
    end

    test "delete_category deletes an unused category", %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Leer")

      result = token |> call_tool("delete_category", %{category_id: group.id}) |> payload()

      assert result["deleted"]["name"] == "Leer"
      refute Enum.any?(Finance.Transactions.list_groups(scope), &(&1.id == group.id))
    end

    test "delete_category refuses a category used by a transaction",
         %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Lebensmittel")
      transaction = transaction_fixture(scope, %{payee: "REWE"})
      Finance.Transactions.assign_group(transaction, group, "manual")

      assert %{"isError" => true} = call_tool(token, "delete_category", %{category_id: group.id})
      assert Enum.any?(Finance.Transactions.list_groups(scope), &(&1.id == group.id))
    end

    test "delete_category refuses a category used by a rule", %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Tanken")

      {:ok, _} =
        Finance.Transactions.create_rule(scope, %{
          "expression" => "payee:*Aral*",
          "group_id" => group.id,
          "name" => "Aral"
        })

      assert %{"isError" => true} = call_tool(token, "delete_category", %{category_id: group.id})
      assert Enum.any?(Finance.Transactions.list_groups(scope), &(&1.id == group.id))
    end

    test "delete_category cannot delete another user's category", %{write_token: token} do
      foreign = group_fixture(user_scope_fixture(), "Fremd")

      assert %{"isError" => true} =
               call_tool(token, "delete_category", %{category_id: foreign.id})

      assert Finance.Repo.get(Finance.TransactionGroup, foreign.id)
    end

    test "update_category renames and moves a category", %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Tanken")
      {:ok, folder} = Finance.CategoryGroups.create(scope, %{"name" => "Mobilität"})

      result =
        token
        |> call_tool("update_category", %{
          category_id: group.id,
          name: "Tanken & ÖPNV",
          category_group_id: folder.id
        })
        |> payload()

      assert result["name"] == "Tanken & ÖPNV"
      assert result["category_group_id"] == folder.id

      assert [%{"category_group" => "Mobilität"}] =
               token
               |> call_tool("list_categories")
               |> payload()
               |> Enum.filter(&(&1["id"] == group.id))

      result =
        token
        |> call_tool("update_category", %{category_id: group.id, remove_from_group: true})
        |> payload()

      assert result["category_group_id"] == nil
    end

    test "update_category refuses a foreign group and an empty change",
         %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Tanken")
      {:ok, foreign} = Finance.CategoryGroups.create(user_scope_fixture(), %{"name" => "Fremd"})

      assert %{"isError" => true} =
               call_tool(token, "update_category", %{
                 category_id: group.id,
                 category_group_id: foreign.id
               })

      assert %{"isError" => true} = call_tool(token, "update_category", %{category_id: group.id})
    end

    test "merge_categories moves transactions and rules, then deletes the source",
         %{scope: scope, write_token: token} do
      source = group_fixture(scope, "Netflix")
      target = group_fixture(scope, "Streaming")
      transaction = transaction_fixture(scope, %{payee: "Netflix"})
      Finance.Transactions.assign_group(transaction, source, "manual")

      {:ok, _} =
        Finance.Transactions.create_rule(scope, %{
          "expression" => "payee:*Netflix*",
          "group_id" => source.id,
          "name" => "Netflix"
        })

      result =
        token
        |> call_tool("merge_categories", %{
          source_category_id: source.id,
          target_category_id: target.id
        })
        |> payload()

      assert result["moved_transactions"] == 1
      assert result["moved_rules"] == 1
      refute Finance.Repo.get(Finance.TransactionGroup, source.id)
      assert Finance.Repo.get!(Finance.Transaction, transaction.id).group_id == target.id
      assert [%{group_id: target_id}] = Finance.Transactions.list_rules(scope)
      assert target_id == target.id
    end

    test "merge_categories refuses the same or a foreign category",
         %{scope: scope, write_token: token} do
      group = group_fixture(scope, "Streaming")
      foreign = group_fixture(user_scope_fixture(), "Fremd")

      assert %{"isError" => true} =
               call_tool(token, "merge_categories", %{
                 source_category_id: group.id,
                 target_category_id: group.id
               })

      assert %{"isError" => true} =
               call_tool(token, "merge_categories", %{
                 source_category_id: foreign.id,
                 target_category_id: group.id
               })

      assert Finance.Repo.get(Finance.TransactionGroup, foreign.id)
    end

    test "set_merchant_icon stores the logo under the booking's merchant key",
         %{scope: scope, write_token: token} do
      result =
        token
        |> call_tool("set_merchant_icon", %{
          merchant: "ROSSMANN 1137 MUELHEIM",
          url: "https://example.test/logo.png"
        })
        |> payload()

      assert result["merchant"] == "ROSSMANN"
      assert result["icon_url"] == "https://example.test/logo.png"
      assert %{source: "url"} = Finance.Merchants.list(scope)["ROSSMANN"]
    end

    test "set_merchant_icon accepts a bank key", %{scope: scope, write_token: token} do
      token
      |> call_tool("set_merchant_icon", %{merchant: "bank:DKB", url: "example.test/logo.png"})
      |> payload()

      assert Map.has_key?(Finance.Merchants.list(scope), "bank:dkb")
    end

    test "set_merchant_icon refuses a page without an icon and a nameless merchant",
         %{scope: scope, write_token: token} do
      assert %{"isError" => true} =
               call_tool(token, "set_merchant_icon", %{
                 merchant: "ROSSMANN",
                 url: "https://missing.test/"
               })

      assert %{"isError" => true} =
               call_tool(token, "set_merchant_icon", %{
                 merchant: "1234",
                 url: "https://example.test/logo.png"
               })

      assert Finance.Merchants.list(scope) == %{}
    end

    test "write tools only touch the caller's transactions", %{write_token: token} do
      foreign = transaction_fixture(user_scope_fixture(), %{payee: "REWE"})

      assert %{"isError" => true} =
               call_tool(token, "set_note", %{transaction_id: foreign.id, note: "x"})
    end
  end
end
