defmodule FinanceWeb.MCP.Tools.ListAccounts do
  @moduledoc "Lists the user's bank accounts with their current balances."

  use Anubis.Server.Component,
    type: :tool,
    name: "list_accounts",
    annotations: %{readOnlyHint: true}

  alias Finance.Accounts
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    frame
    |> Helpers.scope()
    |> Accounts.list_accounts()
    |> Enum.map(fn account ->
      %{
        id: account.id,
        name: account.name,
        bank: account.bank,
        iban: account.iban,
        type: account.type,
        currency: account.currency,
        balance: account.current_balance,
        closed: account.closed
      }
    end)
    |> Helpers.reply(frame)
  end
end
