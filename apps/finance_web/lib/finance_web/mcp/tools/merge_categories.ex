defmodule FinanceWeb.MCP.Tools.MergeCategories do
  @moduledoc """
  Merges one transaction category into another: its transactions and rules
  move to the target, then the source category is deleted. Only offered to
  tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "merge_categories",
    annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: false}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:source_category_id, :integer,
      required: true,
      description: "Category to merge and delete (id from list_categories)"
    )

    field(:target_category_id, :integer,
      required: true,
      description: "Category that receives the transactions and rules"
    )
  end

  @impl true
  def execute(%{source_category_id: source, target_category_id: target}, frame) do
    case Transactions.merge_group(Helpers.scope(frame), source, target) do
      {:ok, %{target: group, transactions: transactions, rules: rules}} ->
        Helpers.reply(
          %{
            merged_into: %{id: group.id, name: group.name},
            deleted_category_id: source,
            moved_transactions: transactions,
            moved_rules: rules
          },
          frame
        )

      {:error, :not_found} ->
        Helpers.error("category #{source} or #{target} not found", frame)

      {:error, :same_category} ->
        Helpers.error("source and target are the same category", frame)

      {:error, :currency_mismatch} ->
        Helpers.error("categories have different currencies and cannot be merged", frame)
    end
  end
end
