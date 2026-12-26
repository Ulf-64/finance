defmodule FinanceWeb.MCP.Tools.ListCategories do
  @moduledoc "Lists the user's transaction categories with their group and budget."

  use Anubis.Server.Component,
    type: :tool,
    name: "list_categories",
    annotations: %{readOnlyHint: true}

  alias Finance.CategoryGroups
  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    scope = Helpers.scope(frame)
    paths = Map.new(CategoryGroups.group_options(scope), fn {path, id} -> {id, path} end)

    scope
    |> Transactions.list_groups()
    |> Enum.map(fn group ->
      %{
        id: group.id,
        name: group.name,
        category_group_id: group.category_group_id,
        category_group: paths[group.category_group_id],
        currency: group.currency,
        budget_amount: group.budget_amount,
        budget_interval: group.budget_interval
      }
    end)
    |> Helpers.reply(frame)
  end
end
