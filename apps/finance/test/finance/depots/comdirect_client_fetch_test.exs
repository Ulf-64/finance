defmodule Finance.Depots.ComdirectClientFetchTest do
  use ExUnit.Case, async: false

  alias Finance.Depots.ComdirectClient

  @session %{
    access_token: "access-token",
    session_id: "session123",
    session_identifier: "identifier-1",
    challenge_id: "challenge-1"
  }

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :comdirect)

    Application.put_env(:finance, :comdirect,
      client_id: "client-id",
      client_secret: "client-secret",
      base_url: "http://localhost:#{bypass.port}"
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:finance, :comdirect, previous)
      else
        Application.delete_env(:finance, :comdirect)
      end
    end)

    %{bypass: bypass}
  end

  test "fetches only depots and positions for the depots part", %{bypass: bypass} do
    Bypass.expect_once(
      bypass,
      "PATCH",
      "/api/session/clients/user/v1/sessions/identifier-1",
      fn conn ->
        Plug.Conn.resp(conn, 204, "")
      end
    )

    Bypass.expect_once(bypass, "POST", "/oauth/token", fn conn ->
      json(conn, %{"access_token" => "brokerage-token"})
    end)

    Bypass.expect_once(bypass, "GET", "/api/brokerage/clients/user/v3/depots", fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer brokerage-token"]
      json(conn, %{"values" => [%{"depotId" => "D1", "depotDisplayId" => "123"}]})
    end)

    Bypass.expect_once(bypass, "GET", "/api/brokerage/v3/depots/D1/positions", fn conn ->
      json(conn, %{"values" => []})
    end)

    Bypass.expect_once(bypass, "GET", "/api/brokerage/v3/depots/D1/transactions", fn conn ->
      json(conn, %{"values" => []})
    end)

    # No balances/transactions expectations: Bypass fails on any banking call.
    assert {:ok, %{depots: [depot]} = result} = ComdirectClient.fetch(@session, nil, :depots)
    refute Map.has_key?(result, :ledger)
    assert depot.external_id == "D1"
    assert depot.display_id == "123"
  end

  describe "depot transactions" do
    setup %{bypass: bypass} do
      Bypass.expect_once(
        bypass,
        "PATCH",
        "/api/session/clients/user/v1/sessions/identifier-1",
        &Plug.Conn.resp(&1, 204, "")
      )

      Bypass.expect_once(bypass, "POST", "/oauth/token", fn conn ->
        json(conn, %{"access_token" => "brokerage-token"})
      end)

      Bypass.expect_once(bypass, "GET", "/api/brokerage/clients/user/v3/depots", fn conn ->
        json(conn, %{"values" => [%{"depotId" => "D1", "depotDisplayId" => "123"}]})
      end)

      Bypass.expect_once(bypass, "GET", "/api/brokerage/v3/depots/D1/positions", fn conn ->
        json(conn, %{"values" => []})
      end)

      :ok
    end

    test "maps booked buys and sells to trades and skips everything else", %{bypass: bypass} do
      Bypass.expect_once(bypass, "GET", "/api/brokerage/v3/depots/D1/transactions", fn conn ->
        assert conn.query_string =~ "with-attr=instrument"

        json(conn, %{
          "values" => [
            transaction("T1", "BUY", "2026-02-03", "10", "100.5", "EUR", "SHARE"),
            transaction("T2", "SELL", "2026-05-04", "4", "120", "EUR", "ETF"),
            transaction("T3", "SELL", "2026-06-01", "1", "90", "USD", "SHARE"),
            # Not a trade: a transfer carries no price.
            transaction("T4", "TRANSFER_IN", "2026-01-01", "5", "0", "EUR", "SHARE"),
            # Not booked yet.
            Map.put(
              transaction("T5", "BUY", "2026-07-01", "1", "1", "EUR", "SHARE"),
              "bookingStatus",
              "NOT_BOOKED"
            )
          ]
        })
      end)

      assert {:ok, %{depots: [depot]}} = ComdirectClient.fetch(@session, nil, :depots)
      assert [buy, sell, usd] = depot.trades

      assert buy.external_id == "T1"
      assert buy.side == "buy"
      assert buy.isin == "DE0007164600"
      assert buy.asset_class == "share"
      assert buy.source == "comdirect"
      assert Decimal.equal?(buy.price, "100.5")
      assert Decimal.equal?(buy.fx_rate_eur, 1)
      assert buy.executed_at == ~U[2026-02-03 00:00:00Z]

      assert sell.side == "sell"
      assert sell.asset_class == "fund"
      # Foreign currency without a rate: unknown in the estimate, never 1:1.
      assert usd.currency == "USD"
      assert usd.fx_rate_eur == nil
    end

    test "a failing transactions call keeps the positions sync", %{bypass: bypass} do
      Bypass.expect_once(bypass, "GET", "/api/brokerage/v3/depots/D1/transactions", fn conn ->
        Plug.Conn.resp(conn, 403, "")
      end)

      assert {:ok, %{depots: [%{trades: []}]}} = ComdirectClient.fetch(@session, nil, :depots)
    end
  end

  defp transaction(id, type, date, quantity, price, currency, instrument_type) do
    %{
      "transactionId" => id,
      "transactionType" => type,
      "bookingStatus" => "BOOKED",
      "businessDate" => date,
      "bookingDate" => date,
      "quantity" => %{"value" => quantity, "unit" => "XXX"},
      "executionPrice" => %{"value" => price, "unit" => currency},
      "instrument" => %{
        "isin" => "DE0007164600",
        "name" => "SAP SE",
        "staticData" => %{"instrumentType" => instrument_type}
      }
    }
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(200, Jason.encode!(body))
  end
end
