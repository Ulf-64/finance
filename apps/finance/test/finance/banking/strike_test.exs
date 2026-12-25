defmodule Finance.Banking.StrikeTest do
  use Finance.DataCase, async: false

  import ExUnit.CaptureLog
  import Finance.AccountsFixtures

  alias Finance.Account
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Banking.StrikeClient
  alias Finance.Banking.StrikeSyncWorker

  setup do
    bypass = Bypass.open()
    previous = Application.get_env(:finance, :strike)

    Application.put_env(:finance, :strike,
      api_key: "strike-key",
      base_url: "http://localhost:#{bypass.port}"
    )

    on_exit(fn -> Application.put_env(:finance, :strike, previous) end)

    %{bypass: bypass, scope: user_scope_fixture()}
  end

  describe "StrikeClient" do
    test "reads balances with the bearer key", %{bypass: bypass} do
      Bypass.expect_once(bypass, "GET", "/v1/balances", fn conn ->
        assert ["Bearer strike-key"] = Plug.Conn.get_req_header(conn, "authorization")
        json(conn, [%{"currency" => "BTC", "total" => "0.5"}])
      end)

      assert {:ok, [%{"currency" => "BTC"}]} = StrikeClient.balances()
    end

    test "returns the API error", %{bypass: bypass} do
      Bypass.expect_once(bypass, "GET", "/v1/balances", fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.resp(401, Jason.encode!(%{"data" => %{"message" => "Unauthorized"}}))
      end)

      capture_log(fn ->
        assert {:error, {:strike, 401, "Unauthorized"}} = StrikeClient.balances()
      end)
    end

    test "requires an API key" do
      Application.put_env(:finance, :strike, api_key: nil)

      refute StrikeClient.configured?()
      assert {:error, :missing_token} = StrikeClient.balances()
    end
  end

  describe "strike_sync/1" do
    test "imports one account per non-zero currency, BTC valued in EUR",
         %{bypass: bypass, scope: scope} do
      stub_api(bypass, [
        %{"currency" => "BTC", "total" => "0.01000000"},
        %{"currency" => "EUR", "total" => "12.50"},
        %{"currency" => "USD", "total" => "0.00"}
      ])

      assert {:ok, %{accounts: 2}} = Banking.strike_sync(scope)

      accounts = strike_accounts(scope)
      assert accounts |> Map.keys() |> Enum.sort() == ["BTC", "EUR"]

      btc = accounts["BTC"]
      assert btc.name == "Strike.me Wallet BTC"
      assert btc.currency == "EUR"
      assert Decimal.eq?(btc.balance, "900.00")

      assert accounts["EUR"].currency == "EUR"
      assert Decimal.eq?(accounts["EUR"].balance, "12.50")
    end

    test "updates an existing account when its balance drops to zero",
         %{bypass: bypass, scope: scope} do
      stub_api(bypass, [%{"currency" => "EUR", "total" => "5.00"}])
      assert {:ok, _} = Banking.strike_sync(scope)

      stub_api(bypass, [%{"currency" => "EUR", "total" => "0"}])
      assert {:ok, %{accounts: 1}} = Banking.strike_sync(scope)

      assert Decimal.eq?(strike_accounts(scope)["EUR"].balance, 0)
    end
  end

  describe "StrikeSyncWorker" do
    test "refreshes active Strike connections", %{bypass: bypass, scope: scope} do
      stub_api(bypass, [%{"currency" => "EUR", "total" => "5.00"}])
      assert {:ok, _} = Banking.strike_sync(scope)

      stub_api(bypass, [%{"currency" => "EUR", "total" => "7.00"}])
      assert :ok = perform_job(StrikeSyncWorker, %{})

      assert Decimal.eq?(strike_accounts(scope)["EUR"].balance, "7.00")
    end

    test "skips revoked connections", %{bypass: bypass, scope: scope} do
      stub_api(bypass, [%{"currency" => "EUR", "total" => "5.00"}])
      assert {:ok, _} = Banking.strike_sync(scope)

      Repo.update_all(BankConnection, set: [status: "revoked"])
      Bypass.down(bypass)

      assert :ok = perform_job(StrikeSyncWorker, %{})
      assert Decimal.eq?(strike_accounts(scope)["EUR"].balance, "5.00")
    end
  end

  defp perform_job(worker, args), do: worker.perform(%Oban.Job{args: args})

  defp stub_api(bypass, balances) do
    Bypass.stub(bypass, "GET", "/v1/balances", &json(&1, balances))

    Bypass.stub(bypass, "GET", "/v1/rates/ticker", fn conn ->
      json(conn, [
        %{"amount" => "98000.00", "sourceCurrency" => "BTC", "targetCurrency" => "USD"},
        %{"amount" => "90000.00", "sourceCurrency" => "BTC", "targetCurrency" => "EUR"}
      ])
    end)
  end

  defp strike_accounts(scope) do
    Account
    |> where(user_id: ^scope.user.id)
    |> Repo.all()
    |> Map.new(&{&1.external_id, &1})
  end

  defp json(conn, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.resp(200, Jason.encode!(body))
  end
end
