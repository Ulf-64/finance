defmodule FinanceWeb.MCP.Tools.CreateCategory do
  @moduledoc """
  Creates a transaction category. Only offered to tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "create_category",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: false}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:name, :string, required: true, description: "Category name, unique per user")
  end

  @impl true
  def execute(%{name: name}, frame) do
    case Transactions.create_group(Helpers.scope(frame), %{"name" => name}) do
      {:ok, group} ->
        Helpers.reply(%{id: group.id, name: group.name, currency: group.currency}, frame)

      {:error, changeset} ->
        Helpers.error(Helpers.changeset_error(changeset), frame)
    end
  end
end
