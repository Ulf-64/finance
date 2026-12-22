defmodule FinanceWeb.MCP.Tools.BudgetStatus do
  @moduledoc """
  Every category with a budget: the current period (month, quarter or year),
  the budget, the spend so far, what is left and the progress in percent,
  most stretched first.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "budget_status",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    frame
    |> Helpers.scope()
    |> Transactions.budgets_with_current_spend()
    |> Enum.map(fn b ->
      %{
        category_id: b.group.id,
        category: b.group.name,
        currency: b.group.currency || "EUR",
        interval: b.budget_interval,
        period_start: b.period_start,
        period_end: b.period_end,
        budget: b.budget_amount,
        spent: b.current_spend,
        left: Decimal.sub(b.budget_amount, b.current_spend),
        progress_pct: Float.round(b.progress_pct, 1)
      }
    end)
    |> Helpers.reply(frame)
  end
end
