defmodule Finance.RuleTest do
  use ExUnit.Case, async: true

  alias Finance.Rule
  alias Finance.Transaction

  @valid %{"name" => "Amazon", "group_id" => 1, "expression" => "name:amazon"}

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end)
  end

  describe "changeset/2" do
    test "accepts a valid expression and trims it" do
      changeset = Rule.changeset(%Rule{}, Map.put(@valid, "expression", "  name:amazon \n"))
      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :expression) == "name:amazon"
    end

    test "requires an expression" do
      changeset = Rule.changeset(%Rule{}, Map.delete(@valid, "expression"))
      assert %{expression: [_]} = errors_on(changeset)
    end

    test "reports a syntax error on the expression field" do
      changeset = Rule.changeset(%Rule{}, Map.put(@valid, "expression", "(amazon"))
      refute changeset.valid?
      assert %{expression: [message]} = errors_on(changeset)
      assert message =~ "Klammer"
    end

    test "normalizes comma-separated tags" do
      changeset = Rule.changeset(%Rule{}, Map.put(@valid, "tags", " online, abo ,,online"))
      assert Ecto.Changeset.get_field(changeset, :tags) == ["online", "abo"]
    end
  end

  describe "matches?/2" do
    test "evaluates the expression against the transaction" do
      rule = %Rule{expression: "name:amazon AND amount<0"}
      assert Rule.matches?(rule, %Transaction{payee: "AMAZON EU", amount: Decimal.new("-5")})
      refute Rule.matches?(rule, %Transaction{payee: "AMAZON EU", amount: Decimal.new("5")})
    end

    test "uses the compiled expression when present" do
      rule = Rule.compile(%Rule{expression: "rewe"})
      assert rule.compiled
      assert Rule.matches?(rule, %Transaction{payee: "REWE"})
    end
  end
end
