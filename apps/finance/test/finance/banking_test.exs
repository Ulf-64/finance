defmodule Finance.BankingTest do
  use Finance.DataCase, async: false

  alias Finance.Banking

  @aspsp %{"name" => "DKB", "country" => "DE"}
  @redirect "https://app.test/banking/callback"

  test "start_auth stores a pending connection and returns the redirect URL", %{scope: scope} do
    assert {:ok, %{connection: connection, url: url}} =
             Banking.start_auth(scope, @aspsp, @redirect)

    assert connection.status == "pending"
    assert connection.provider == "stub"
    assert connection.aspsp_name == "DKB"
    assert url =~ "state="

    assert [listed] = Banking.list_connections(scope)
    assert listed.id == connection.id
  end

  test "complete_auth activates the connection and creates the approved accounts", %{scope: scope} do
    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    assert {:ok, completed} = Banking.complete_auth(scope, connection.state, "code-1")

    assert completed.status == "active"
    assert completed.provider_session_id == "stub-session"
    assert completed.state == nil
    assert [account] = completed.accounts
    assert account.external_id == "stub-account-1"
    assert account.iban == "DE89370400440532013000"
    assert account.bank == "DKB"
    assert account.currency == "EUR"
  end

  test "complete_auth names accounts the provider sends without a name", %{scope: scope} do
    # Wise sends currency balances with a blank name and no IBAN.
    Process.put({Finance.Banking.Stub, :accounts}, [
      %{"uid" => "wise-thb", "name" => "", "currency" => "THB", "cash_account_type" => "CACC"},
      %{
        "uid" => "wise-eur",
        "name" => " ",
        "currency" => "EUR",
        "account_id" => %{"iban" => "BE71096123456769"}
      }
    ])

    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    assert {:ok, completed} = Banking.complete_auth(scope, connection.state, "code-1")

    names = completed.accounts |> Enum.map(& &1.name) |> Enum.sort()
    assert names == ["Konto 6769", "Konto THB"]
  end

  test "complete_auth adopts an existing account with the same IBAN", %{scope: scope} do
    {:ok, account} =
      Finance.Accounts.create_account(scope, %{
        "name" => "Mein Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)

    assert {:ok, completed} = Banking.complete_auth(scope, connection.state, "code-1")

    assert [adopted] = completed.accounts
    assert adopted.id == account.id

    reloaded = Repo.get!(Finance.Account, account.id)
    assert reloaded.bank_connection_id == completed.id
    assert reloaded.external_id == "stub-account-1"
    # The user's own name survives the adoption.
    assert reloaded.name == "Mein Girokonto"
  end

  test "complete_auth rejects an unknown state", %{scope: scope} do
    assert {:error, :unknown_state} = Banking.complete_auth(scope, "does-not-exist", "code-1")
  end

  test "refuses PSD2 authorization while PSD2 is disabled", %{scope: scope} do
    previous = Application.get_env(:finance, :psd2_enabled)
    Application.put_env(:finance, :psd2_enabled, false)
    on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

    assert {:error, :psd2_disabled} = Banking.start_auth(scope, @aspsp, @redirect)
    assert {:error, :psd2_disabled} = Banking.list_aspsps("DE")
    assert Banking.list_connections(scope) == []
  end

  test "remove_connection deletes only inactive connections without accounts", %{scope: scope} do
    {:ok, %{connection: leftover}} = Banking.start_auth(scope, @aspsp, @redirect)
    {:ok, revoked} = Banking.disconnect(scope, leftover)

    assert {:ok, _deleted} = Banking.remove_connection(scope, revoked)
    assert Repo.get(Finance.Banking.BankConnection, revoked.id) == nil

    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)
    {:ok, completed} = Banking.complete_auth(scope, connection.state, "code-1")
    assert {:error, :active} = Banking.remove_connection(scope, completed)

    {:ok, revoked} = Banking.disconnect(scope, completed)
    assert {:error, :has_accounts} = Banking.remove_connection(scope, revoked)
  end

  test "disconnect revokes the connection but keeps local financial history", %{scope: scope} do
    {:ok, %{connection: connection}} = Banking.start_auth(scope, @aspsp, @redirect)
    {:ok, completed} = Banking.complete_auth(scope, connection.state, "code-1")
    [account] = completed.accounts

    assert {:ok, revoked} = Banking.disconnect(scope, completed)
    assert revoked.status == "revoked"
    assert revoked.provider_session_id == nil

    assert %Finance.Account{} = Repo.get(Finance.Account, account.id)
  end
end
