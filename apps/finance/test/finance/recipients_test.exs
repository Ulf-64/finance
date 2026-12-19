defmodule Finance.RecipientsTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Accounts.Scope
  alias Finance.Recipients

  setup do
    %{scope: Scope.for_user(user_fixture())}
  end

  test "remember/2 inserts once per IBAN and refreshes the name", %{scope: scope} do
    assert {:ok, _} =
             Recipients.remember(scope, %{name: "Stadtwerke", iban: "DE02 1203 0000 0000 2020 51"})

    assert {:ok, _} =
             Recipients.remember(scope, %{
               "name" => "Stadtwerke Köln",
               "iban" => "DE02120300000000202051",
               "bic" => "BYLADEM1001"
             })

    assert [recipient] = Recipients.list(scope)
    assert recipient.name == "Stadtwerke Köln"
    assert recipient.bic == "BYLADEM1001"
  end

  test "remember/2 ignores incomplete data", %{scope: scope} do
    assert :ignored = Recipients.remember(scope, %{name: "Ohne IBAN"})
    assert Recipients.list(scope) == []
  end

  test "rejects a duplicate IBAN on manual create", %{scope: scope} do
    attrs = %{"name" => "A", "iban" => "DE02120300000000202051"}
    {:ok, _} = Recipients.create(scope, attrs)

    assert {:error, changeset} = Recipients.create(scope, attrs)
    assert %{iban: ["ist bereits gespeichert"]} = errors_on(changeset)
  end
end
