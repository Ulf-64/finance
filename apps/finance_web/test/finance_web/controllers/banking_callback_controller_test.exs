defmodule FinanceWeb.BankingCallbackControllerTest do
  use FinanceWeb.ConnCase, async: false

  setup :register_and_log_in_user

  alias Finance.Banking
  alias Finance.Repo

  @redirect "https://app.test/banking/callback"
  @aspsp %{"name" => "DKB", "country" => "DE"}

  test "activates a pending connection and creates the approved accounts", %{
    conn: conn,
    scope: scope
  } do
    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    conn = get(conn, ~p"/banking/callback?state=#{connection.state}&code=code-1")

    assert redirected_to(conn) == ~p"/accounts"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Bank verbunden"

    active = Banking.get_connection!(scope, connection.id)
    assert active.status == "active"
    assert active.provider_session_id == "stub-session"

    assert [account] = Repo.preload(active, :accounts).accounts
    assert account.external_id == "stub-account-1"
    assert account.iban == "DE89370400440532013000"
  end

  test "returns to the setup wizard when it started the authorization", %{
    conn: conn,
    scope: scope
  } do
    {:ok, %{connection: connection}} =
      Banking.start_auth(scope, @aspsp, @redirect, metadata: %{"return_to" => "accounts_connect"})

    conn = get(conn, ~p"/banking/callback?state=#{connection.state}&code=code-1")

    assert redirected_to(conn) == ~p"/accounts/connect?verbunden=#{connection.id}"
  end

  test "records a denied authorization", %{conn: conn, scope: scope} do
    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    conn =
      get(
        conn,
        ~p"/banking/callback?state=#{connection.state}&error=access_denied&error_description=Cancelled"
      )

    assert redirected_to(conn) == ~p"/accounts"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "abgebrochen"

    assert Banking.get_connection!(scope, connection.id).status == "denied"
  end

  test "reports a provider failure without blaming the user", %{conn: conn, scope: scope} do
    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    conn =
      get(conn, ~p"/banking/callback?state=#{connection.state}&error=server_error")

    assert redirected_to(conn) == ~p"/accounts"
    flash = Phoenix.Flash.get(conn.assigns.flash, :error)
    assert flash =~ "server_error"
    refute flash =~ "abgebrochen"

    assert Banking.get_connection!(scope, connection.id).status == "denied"
  end

  test "rejects an unknown state", %{conn: conn} do
    conn = get(conn, ~p"/banking/callback?state=does-not-exist&code=code-1")

    assert redirected_to(conn) == ~p"/accounts"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "abgelaufen"
  end

  test "rejects an incomplete callback", %{conn: conn} do
    conn = get(conn, ~p"/banking/callback")

    assert redirected_to(conn) == ~p"/accounts"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "unvollständig"
  end
end
