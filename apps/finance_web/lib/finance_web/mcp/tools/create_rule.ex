defmodule FinanceWeb.MCP.Tools.CreateRule do
  @moduledoc """
  Creates a categorization rule (MoneyMoney rule syntax, check it with
  test_rule first) at the end of the rule order and applies it to all
  uncategorized transactions. Only offered to tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "create_rule",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: false}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:expression, :string, required: true, description: "Rule expression")
    field(:category_id, :integer, required: true, description: "Category id from list_categories")
    field(:name, :string, description: "Rule name (default: the expression)")
  end

  @impl true
  def execute(%{expression: expression, category_id: category_id} = params, frame) do
    attrs = %{
      "expression" => expression,
      "group_id" => category_id,
      "name" => params[:name] || expression
    }

    case Transactions.create_rule(Helpers.scope(frame), attrs) do
      {:ok, %{rule: rule, applied: applied}} ->
        %{
          id: rule.id,
          name: rule.name,
          expression: rule.expression,
          category: rule.group && rule.group.name,
          position: rule.position,
          applied_to: applied
        }
        |> Helpers.reply(frame)

      {:error, changeset} ->
        Helpers.error(Helpers.changeset_error(changeset), frame)
    end
  end
end
