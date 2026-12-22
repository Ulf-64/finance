defmodule FinanceWeb.MCP.Tools.AddTags do
  @moduledoc """
  Adds tags to one transaction; tags it already has stay. Only offered to
  tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "add_tags",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}

  alias FinanceWeb.MCP.Helpers

  schema do
    field(:transaction_id, :integer, required: true, description: "Transaction id")
    field(:tags, {:list, :string}, required: true, description: "Tags to add")
  end

  @impl true
  def execute(%{transaction_id: id, tags: tags}, frame) do
    Helpers.update_transaction(
      Helpers.scope(frame),
      id,
      fn t -> %{tags: Enum.uniq((t.tags || []) ++ tags)} end,
      frame
    )
  end
end
