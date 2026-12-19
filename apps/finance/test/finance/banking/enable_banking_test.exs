defmodule Finance.Banking.EnableBankingTest do
  use ExUnit.Case, async: false

  alias Finance.Banking.EnableBanking

  setup do
    bypass = Bypass.open()
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_record, pem} = JOSE.JWK.to_pem(jwk)
    previous = Application.get_env(:finance, :enable_banking)

    Application.put_env(:finance, :enable_banking,
      app_id: "app-123",
      private_key: pem,
      base_url: "http://localhost:#{bypass.port}",
      audience: "api.enablebanking.com"
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:finance, :enable_banking, previous)
      else
        Application.delete_env(:finance, :enable_banking)
      end
    end)

    %{bypass: bypass}
  end

  test "list_aspsps sends a bearer JWT and returns the bank list", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/aspsps", fn conn ->
      assert ["Bearer " <> token] = Plug.Conn.get_req_header(conn, "authorization")
      assert length(String.split(token, ".")) == 3
      assert conn.query_string =~ "country=DE"

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(
        200,
        Jason.encode!(%{"aspsps" => [%{"name" => "DKB", "country" => "DE"}]})
      )
    end)

    assert {:ok, [%{"name" => "DKB"}]} = EnableBanking.list_aspsps("DE")
  end

  test "start_auth posts the consent request and returns the redirect URL", %{bypass: bypass} do
    Bypass.expect_once(bypass, "POST", "/auth", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      payload = Jason.decode!(body)

      assert payload["aspsp"] == %{"country" => "DE", "name" => "DKB"}
      assert payload["redirect_url"] == "https://app.test/banking/callback"
      assert payload["state"] == "state-1"
      assert payload["access"]["balances"] == true
      assert payload["access"]["transactions"] == true
      assert {:ok, valid_until, _offset} = DateTime.from_iso8601(payload["access"]["valid_until"])
      assert DateTime.compare(valid_until, DateTime.utc_now()) == :gt

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(
        200,
        Jason.encode!(%{"url" => "https://bank.example/auth", "authorization_id" => "a1"})
      )
    end)

    assert {:ok, %{url: "https://bank.example/auth"}} =
             EnableBanking.start_auth(
               %{"name" => "DKB", "country" => "DE"},
               "https://app.test/banking/callback",
               "state-1"
             )
  end

  test "complete_auth exchanges the code for a session", %{bypass: bypass} do
    Bypass.expect_once(bypass, "POST", "/sessions", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert Jason.decode!(body) == %{"code" => "code-1"}

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(
        200,
        Jason.encode!(%{
          "session_id" => "session-1",
          "accounts" => [%{"uid" => "acc-1", "currency" => "EUR"}],
          "access" => %{"valid_until" => "2027-05-09T12:00:00Z"}
        })
      )
    end)

    assert {:ok, %{session_id: "session-1", valid_until: valid_until, accounts: [account]}} =
             EnableBanking.complete_auth("code-1")

    assert valid_until == ~U[2027-05-09 12:00:00Z]
    assert account["uid"] == "acc-1"
  end

  test "delete_session calls the session endpoint", %{bypass: bypass} do
    Bypass.expect_once(bypass, "DELETE", "/sessions/session-1", fn conn ->
      Plug.Conn.resp(conn, 204, "")
    end)

    assert :ok = EnableBanking.delete_session("session-1")
  end

  test "returns :not_configured without an application id", %{bypass: _bypass} do
    Application.put_env(:finance, :enable_banking, app_id: nil, private_key: "irrelevant")

    assert {:error, :not_configured} = EnableBanking.list_aspsps("DE")
  end

  test "maps provider errors to a tagged tuple", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/accounts/acc-1/balances", fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(429, Jason.encode!(%{"error" => "rate_limited"}))
    end)

    assert {:error, {:enable_banking, 429, %{"error" => "rate_limited"}}} =
             EnableBanking.fetch_balances("acc-1")
  end
end
