defmodule Finance.PaymentTemplatesTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Accounts.Scope
  alias Finance.PaymentTemplates
  alias Finance.Recipients

  setup do
    %{scope: Scope.for_user(user_fixture())}
  end

  defp template_attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "name" => "Miete",
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "de02 1203 0000 0000 2020 51",
        "amount" => "850",
        "remittance" => "Miete"
      },
      overrides
    )
  end

  test "creates a template and remembers its recipient", %{scope: scope} do
    assert {:ok, template} = PaymentTemplates.create(scope, template_attrs())
    assert template.creditor_iban == "DE02120300000000202051"
    assert [%{name: "Miete"}] = PaymentTemplates.list(scope)
    assert [%{iban: "DE02120300000000202051"}] = Recipients.list(scope)
  end

  test "requires a name and a valid IBAN", %{scope: scope} do
    assert {:error, changeset} =
             PaymentTemplates.create(
               scope,
               template_attrs(%{"name" => "", "creditor_iban" => "X"})
             )

    assert %{name: [_], creditor_iban: [_]} = errors_on(changeset)
  end

  test "deleting a group keeps its templates ungrouped", %{scope: scope} do
    {:ok, group} = PaymentTemplates.create_group(scope, %{"name" => "Wohnen"})
    {:ok, template} = PaymentTemplates.create(scope, template_attrs(%{"group_id" => group.id}))

    assert {:error, changeset} = PaymentTemplates.create_group(scope, %{"name" => "Wohnen"})
    assert %{name: ["gibt es schon"]} = errors_on(changeset)

    assert {:ok, _} = PaymentTemplates.delete_group(scope, group)
    assert PaymentTemplates.get!(scope, template.id).group_id == nil
  end

  test "templates are private to their user", %{scope: scope} do
    {:ok, template} = PaymentTemplates.create(scope, template_attrs())
    other = Scope.for_user(user_fixture())

    assert PaymentTemplates.list(other) == []
    assert_raise Ecto.NoResultsError, fn -> PaymentTemplates.get!(other, template.id) end
    assert_raise Ecto.NoResultsError, fn -> PaymentTemplates.delete(other, template) end
  end

  test "rejects another user's group", %{scope: scope} do
    other = Scope.for_user(user_fixture())
    {:ok, foreign} = PaymentTemplates.create_group(other, %{"name" => "Fremd"})

    assert {:error, changeset} =
             PaymentTemplates.create(scope, template_attrs(%{"group_id" => foreign.id}))

    assert %{group_id: ["ist keine eigene Gruppe"]} = errors_on(changeset)

    {:ok, template} = PaymentTemplates.create(scope, template_attrs())

    assert {:error, changeset} =
             PaymentTemplates.update(scope, template, %{"group_id" => foreign.id})

    assert %{group_id: ["ist keine eigene Gruppe"]} = errors_on(changeset)
  end
end
