defmodule FinanceWeb.MCP.Tools.ListCategories do
  @moduledoc "Lists the user's transaction categories with their budgets."

  use Anubis.Server.Component,
    type: :tool,
    name: "list_categories",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    frame
    |> Helpers.scope()
    |> Transactions.list_groups()
    |> Enum.map(fn group ->
      %{
        id: group.id,
        name: group.name,
        currency: group.currency,
        budget_amount: group.budget_amount,
        budget_interval: group.budget_interval
      }
    end)
    |> Helpers.reply(frame)
  end
end
