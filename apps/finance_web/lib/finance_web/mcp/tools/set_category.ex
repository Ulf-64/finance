defmodule FinanceWeb.MCP.Tools.SetCategory do
  @moduledoc """
  Sets the category of one transaction, as a manual assignment that rules do
  not overwrite. Only offered to tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "set_category",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:transaction_id, :integer, required: true, description: "Transaction id")
    field(:category_id, :integer, required: true, description: "Category id from list_categories")
  end

  @impl true
  def execute(%{transaction_id: id, category_id: category_id}, frame) do
    scope = Helpers.scope(frame)

    with {:ok, transaction} <- Helpers.fetch_transaction(scope, id),
         :ok <- not_split(transaction),
         {:ok, _} <- Transactions.set_group(scope, transaction, category_id) do
      scope
      |> Transactions.get_transaction!(id)
      |> Helpers.transaction()
      |> Helpers.reply(frame)
    else
      {:error, :group_not_found} -> Helpers.error("category #{category_id} not found", frame)
      {:error, message} when is_binary(message) -> Helpers.error(message, frame)
      {:error, %Ecto.Changeset{} = cs} -> Helpers.error(Helpers.changeset_error(cs), frame)
    end
  end

  # A split booking carries its categories on its parts.
  defp not_split(%{splitted: 1}),
    do: {:error, "transaction is split; set the category on its parts instead"}

  defp not_split(_transaction), do: :ok
end
