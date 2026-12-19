defmodule FinanceWeb.MCP.Tools.ListRules do
  @moduledoc """
  Lists the categorization rules in evaluation order: the first active rule
  whose expression matches a transaction assigns its category. Expressions
  use the MoneyMoney rule syntax (AND/OR/NOT, keys like payee:, purpose:,
  amount:, wildcards and regex).
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "list_rules",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    frame
    |> Helpers.scope()
    |> Transactions.list_rules()
    |> Enum.map(fn rule ->
      %{
        id: rule.id,
        position: rule.position,
        name: rule.name,
        expression: rule.expression,
        category: rule.group && rule.group.name,
        active: rule.active
      }
    end)
    |> Helpers.reply(frame)
  end
end
