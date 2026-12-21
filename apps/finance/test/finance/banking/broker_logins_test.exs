defmodule Finance.Banking.BrokerLoginsTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Banking.BrokerLogins

  setup do
    scope = user_scope_fixture()
    on_exit(fn -> BrokerLogins.forget_pin(scope, "comdirect") end)
    %{scope: scope}
  end

  test "stores the login id and caches the PIN", %{scope: scope} do
    assert BrokerLogins.login_id(scope, "comdirect") == nil
    assert BrokerLogins.pin(scope, "comdirect") == nil

    assert :ok = BrokerLogins.remember(scope, "comdirect", " 12345678 ", "0000")

    assert BrokerLogins.login_id(scope, "comdirect") == "12345678"
    assert BrokerLogins.pin(scope, "comdirect") == "0000"
    assert BrokerLogins.pin_cached?(scope, "comdirect")
  end

  test "updates the login id and keeps it when the PIN is forgotten", %{scope: scope} do
    :ok = BrokerLogins.remember(scope, "comdirect", "11111111", "0000")
    :ok = BrokerLogins.remember(scope, "comdirect", "22222222", "1234")

    assert BrokerLogins.login_id(scope, "comdirect") == "22222222"
    assert BrokerLogins.pin(scope, "comdirect") == "1234"

    BrokerLogins.forget_pin(scope, "comdirect")

    refute BrokerLogins.pin_cached?(scope, "comdirect")
    assert BrokerLogins.login_id(scope, "comdirect") == "22222222"
  end

  test "keeps the credentials per user and provider", %{scope: scope} do
    other = user_scope_fixture()
    :ok = BrokerLogins.remember(scope, "comdirect", "12345678", "0000")

    assert BrokerLogins.login_id(other, "comdirect") == nil
    refute BrokerLogins.pin_cached?(other, "comdirect")
    assert BrokerLogins.login_id(scope, "trade_republic") == nil
  end

  test "rejects unknown providers", %{scope: scope} do
    assert {:error, changeset} = BrokerLogins.remember(scope, "unknown", "1", "0000")
    assert "is invalid" in errors_on(changeset).provider
  end
end
