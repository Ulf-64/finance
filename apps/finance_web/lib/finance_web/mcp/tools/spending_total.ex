defmodule FinanceWeb.MCP.Tools.SpendingTotal do
  @moduledoc """
  Counts and sums the transactions matching the filters of
  search_transactions, computed in the database and without a row limit.
  One row per currency; amounts are never converted.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "spending_total",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, description: "First booking date, YYYY-MM-DD")
    field(:to, :string, description: "Last booking date, YYYY-MM-DD")
    field(:search, :string, description: "Text contained in payee, payer, purpose or IBAN")
    field(:category_id, :integer, description: "Category id from list_categories")
    field(:account_id, :integer, description: "Account id from list_accounts")
    field(:min_amount, :float, description: "Minimum absolute amount")
    field(:max_amount, :float, description: "Maximum absolute amount")
  end

  @impl true
  def execute(params, frame) do
    with {:ok, from} <- Helpers.date(params[:from], nil),
         {:ok, to} <- Helpers.date(params[:to], nil) do
      frame
      |> Helpers.scope()
      |> Transactions.sum_transactions(
        from_date: from,
        to_date: to,
        search: params[:search],
        group_id: params[:category_id],
        account_id: params[:account_id],
        min_amount: Helpers.decimal(params[:min_amount]),
        max_amount: Helpers.decimal(params[:max_amount]),
        splits: :counted
      )
      |> then(&%{totals: &1})
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end
end
