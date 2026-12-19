defmodule FinanceWeb.MCP.Tools.SearchTransactions do
  @moduledoc """
  Searches the user's transactions, newest first. All filters are optional
  and combine with AND. Split bookings are returned as their parts.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "search_transactions",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, description: "First booking date, YYYY-MM-DD")
    field(:to, :string, description: "Last booking date, YYYY-MM-DD")
    field(:search, :string, description: "Text contained in payee, payer or purpose")
    field(:category_id, :integer, description: "Category id from list_categories")
    field(:account_id, :integer, description: "Account id from list_accounts")
    field(:min_amount, :float, description: "Minimum absolute amount")
    field(:max_amount, :float, description: "Maximum absolute amount")
    field(:limit, :integer, description: "Maximum rows (default 50, at most 200)")
  end

  @impl true
  def execute(params, frame) do
    with {:ok, from} <- Helpers.date(params[:from], nil),
         {:ok, to} <- Helpers.date(params[:to], nil) do
      frame
      |> Helpers.scope()
      |> Transactions.list_transactions(
        from_date: from,
        to_date: to,
        search: params[:search],
        group_id: params[:category_id],
        account_id: params[:account_id],
        min_amount: Helpers.decimal(params[:min_amount]),
        max_amount: Helpers.decimal(params[:max_amount]),
        splits: :counted,
        limit: Helpers.limit(params[:limit], 50)
      )
      |> Enum.map(&Helpers.transaction/1)
      |> then(&%{transactions: &1, note: Helpers.untrusted_note()})
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end
end
