defmodule Finance.Transactions.CategoryImportTest do
  use Finance.DataCase, async: false

  alias Finance.CategoryGroup
  alias Finance.Repo
  alias Finance.TransactionGroup
  alias Finance.Transactions
  alias Finance.Transactions.CategoryImport

  defp category(user, name), do: Repo.get_by!(TransactionGroup, user_id: user.id, name: name)
  defp group_name(%{category_group_id: nil}), do: nil
  defp group_name(%{category_group_id: id}), do: Repo.get!(CategoryGroup, id).name

  test "normalize/1 trims path parts and keeps the backslash separator" do
    assert CategoryImport.normalize(" Privat \\  Auto ") == "Privat\\Auto"
    assert CategoryImport.normalize("  ") == nil
    assert CategoryImport.normalize(nil) == nil
  end

  test "a plain name resolves to an ungrouped category", %{user: user} do
    %{"Lebensmittel" => id} = CategoryImport.resolve(user.id, ["Lebensmittel"])
    assert category(user, "Lebensmittel").id == id
    assert group_name(category(user, "Lebensmittel")) == nil
  end

  test "a path creates the groups and places the category", %{user: user} do
    %{"Privat\\Auto\\Tanken" => id} = CategoryImport.resolve(user.id, ["Privat\\Auto\\Tanken"])

    tanken = Repo.get!(TransactionGroup, id)
    assert tanken.name == "Tanken"
    assert group_name(tanken) == "Auto"
  end

  test "an existing ungrouped category is moved into the group", %{scope: scope, user: user} do
    {:ok, auto} = Transactions.create_group(scope, %{name: "Auto"})

    %{"Privat\\Auto" => id} = CategoryImport.resolve(user.id, ["Privat\\Auto"])

    assert id == auto.id
    assert group_name(Repo.get!(TransactionGroup, id)) == "Privat"
  end

  test "a name taken in another group becomes \"Group - Name\"", %{user: user} do
    %{"Privat\\Auto" => privat_auto} = CategoryImport.resolve(user.id, ["Privat\\Auto"])

    %{"Geschaeft\\Auto" => geschaeft_auto} =
      CategoryImport.resolve(user.id, ["Geschaeft\\Auto"])

    refute privat_auto == geschaeft_auto
    renamed = Repo.get!(TransactionGroup, geschaeft_auto)
    assert renamed.name == "Geschaeft - Auto"
    assert group_name(renamed) == "Geschaeft"

    # Resolving the same path again reuses it.
    assert %{"Geschaeft\\Auto" => ^geschaeft_auto} =
             CategoryImport.resolve(user.id, ["Geschaeft\\Auto"])
  end
end
