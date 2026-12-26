defmodule FinanceWeb.MCP.Tools.DeleteCategory do
  @moduledoc """
  Deletes a transaction category that nothing uses. A category still assigned
  to transactions or referenced by rules is refused. Only offered to tokens
  with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "delete_category",
    annotations: %{readOnlyHint: false, destructiveHint: true, idempotentHint: false}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:category_id, :integer, required: true, description: "Category id from list_categories")
  end

  @impl true
  def execute(%{category_id: id}, frame) do
    case Transactions.delete_unused_group(Helpers.scope(frame), id) do
      {:ok, group} ->
        Helpers.reply(%{deleted: %{id: group.id, name: group.name}}, frame)

      {:error, :not_found} ->
        Helpers.error("category #{id} not found", frame)

      {:error, {:in_use, transactions, rules}} ->
        Helpers.error(
          "category #{id} is in use by #{transactions} transaction(s) and #{rules} rule(s); " <>
            "reassign them first",
          frame
        )

      {:error, %Ecto.Changeset{} = changeset} ->
        Helpers.error(Helpers.changeset_error(changeset), frame)
    end
  end
end
