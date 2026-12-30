defmodule FinanceWeb.MCP.Server do
  @moduledoc """
  MCP server over the user's finance data, served at `/mcp`.

  `FinanceWeb.MCPAuth` resolves the bearer token to `current_scope` and
  `mcp_write?` before every request; the transport copies conn assigns into
  the frame, so each tool reads the scope from `frame.assigns`. The tools
  that change data are only listed and callable with a write token.
  """

  use Anubis.Server,
    name: "finance",
    version: "1.0.0",
    capabilities: [:tools]

  component(FinanceWeb.MCP.Tools.ListAccounts)
  component(FinanceWeb.MCP.Tools.ListCategories)
  component(FinanceWeb.MCP.Tools.SearchTransactions)
  component(FinanceWeb.MCP.Tools.SpendingSummary)
  component(FinanceWeb.MCP.Tools.ListSubscriptions)
  component(FinanceWeb.MCP.Tools.ListRules)
  component(FinanceWeb.MCP.Tools.TestRule)
  component(FinanceWeb.MCP.Tools.UncategorizedTransactions)
  component(FinanceWeb.MCP.Tools.SpendingTotal)
  component(FinanceWeb.MCP.Tools.TopCounterparties)
  component(FinanceWeb.MCP.Tools.ComparePeriods)
  component(FinanceWeb.MCP.Tools.PortfolioSummary)
  component(FinanceWeb.MCP.Tools.PortfolioPerformance)
  component(FinanceWeb.MCP.Tools.LiquidityForecast)
  component(FinanceWeb.MCP.Tools.BudgetStatus)
  component(FinanceWeb.MCP.Tools.TaxOverview)
  component(FinanceWeb.MCP.Tools.SimulateSale)
  component(FinanceWeb.MCP.Tools.AccountBalanceHistory)
  component(FinanceWeb.MCP.Tools.NetWorth)
  component(FinanceWeb.MCP.Tools.Anomalies)
  component(FinanceWeb.MCP.Tools.SetCategory)
  component(FinanceWeb.MCP.Tools.CreateRule)
  component(FinanceWeb.MCP.Tools.SetNote)
  component(FinanceWeb.MCP.Tools.AddTags)
  component(FinanceWeb.MCP.Tools.CreateCategory)
  component(FinanceWeb.MCP.Tools.DeleteCategory)
  component(FinanceWeb.MCP.Tools.UpdateCategory)
  component(FinanceWeb.MCP.Tools.MergeCategories)
  component(FinanceWeb.MCP.Tools.SetMerchantIcon)

  @write_tools ~w(set_category create_rule set_note add_tags create_category delete_category
                   update_category merge_categories set_merchant_icon)

  @impl true
  def init(_client_info, frame), do: {:ok, frame}

  @impl true
  def server_tools(tools, frame) do
    if frame.assigns[:mcp_write?],
      do: tools,
      else: Enum.reject(tools, &(&1.name in @write_tools))
  end
end
