defmodule FinanceWeb.MCP.Tools.UncategorizedTransactions do
  @moduledoc """
  Lists transactions no rule matched (category "Sonstiges"), newest first.
  Useful to find candidates for new rules; check them with test_rule.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "uncategorized_transactions",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:limit, :integer, description: "Maximum rows (default 50, at most 200)")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)

    case Transactions.review_bucket(scope) do
      nil ->
        Helpers.reply(%{total: 0, transactions: []}, frame)

      %{group_id: group_id, count: count} ->
        transactions =
          scope
          |> Transactions.list_transactions(
            group_id: group_id,
            splits: :counted,
            limit: Helpers.limit(params[:limit], 50)
          )
          |> Enum.map(&Helpers.transaction/1)

        Helpers.reply(
          %{total: count, transactions: transactions, note: Helpers.untrusted_note()},
          frame
        )
    end
  end
end
