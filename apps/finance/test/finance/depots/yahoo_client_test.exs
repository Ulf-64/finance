defmodule Finance.Depots.YahooClientTest do
  use ExUnit.Case, async: false

  alias Finance.Depots.YahooClient

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :yahoo_base_url)
    Application.put_env(:finance, :yahoo_base_url, "http://localhost:#{bypass.port}")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:finance, :yahoo_base_url, previous),
        else: Application.delete_env(:finance, :yahoo_base_url)
    end)

    %{bypass: bypass}
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(200, Jason.encode!(body))
  end

  test "history returns daily closes in the exchange's local date", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/v8/finance/chart/SAP.DE", fn conn ->
      params = Plug.Conn.fetch_query_params(conn).query_params
      assert params["interval"] == "1d"
      # 2026-01-01 00:00 UTC up to the day after 2026-01-02.
      assert params["period1"] == "1767225600"
      assert params["period2"] == "1767398400"

      json(conn, %{
        "chart" => %{
          "result" => [
            %{
              "meta" => %{"currency" => "EUR", "gmtoffset" => 3600},
              # 08:00 UTC on three days; the null close is a day without trading.
              "timestamp" => [1_767_254_400, 1_767_340_800, 1_767_427_200],
              "indicators" => %{"quote" => [%{"close" => [100.5, nil, 102]}]}
            }
          ]
        }
      })
    end)

    assert {:ok, %{currency: "EUR", closes: closes}} =
             YahooClient.history("SAP.DE", ~D[2026-01-01], ~D[2026-01-02])

    assert [{~D[2026-01-01], first}, {~D[2026-01-03], second}] = closes
    assert Decimal.equal?(first, "100.5")
    assert Decimal.equal?(second, "102")
  end

  test "history converts London pence into pounds", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/v8/finance/chart/VOD.L", fn conn ->
      json(conn, %{
        "chart" => %{
          "result" => [
            %{
              "meta" => %{"currency" => "GBp", "gmtoffset" => 0},
              "timestamp" => [1_767_254_400],
              "indicators" => %{"quote" => [%{"close" => [7250]}]}
            }
          ]
        }
      })
    end)

    assert {:ok, %{currency: "GBP", closes: [{_date, close}]}} =
             YahooClient.history("VOD.L", ~D[2026-01-01], ~D[2026-01-02])

    assert Decimal.equal?(close, "72.5")
  end

  test "search returns the symbols in Yahoo's order", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/v1/finance/search", fn conn ->
      assert Plug.Conn.fetch_query_params(conn).query_params["q"] == "IE00B3RBWM25"

      json(conn, %{"quotes" => [%{"symbol" => "VWRD.L"}, %{"symbol" => "VGWL.DE"}]})
    end)

    assert {:ok, ["VWRD.L", "VGWL.DE"]} = YahooClient.search("IE00B3RBWM25")
  end

  test "history and search report HTTP errors", %{bypass: bypass} do
    Bypass.expect(bypass, fn conn -> Plug.Conn.resp(conn, 404, "") end)

    assert {:error, {:http_status, 404}} =
             YahooClient.history("NOPE", ~D[2026-01-01], ~D[2026-01-02])

    assert {:error, {:http_status, 404}} = YahooClient.search("NOPE")
  end
end
