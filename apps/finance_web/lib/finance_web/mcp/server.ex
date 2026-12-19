defmodule FinanceWeb.MCP.Server do
  @moduledoc """
  Read-only MCP server over the user's finance data, served at `/mcp`.

  `FinanceWeb.MCPAuth` resolves the bearer token to `current_scope` before
  every request; the transport copies conn assigns into the frame, so each
  tool reads the scope from `frame.assigns`.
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

  @impl true
  def init(_client_info, frame), do: {:ok, frame}
end
