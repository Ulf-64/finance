defmodule FinanceWeb.MCP.Tools.SetNote do
  @moduledoc """
  Replaces the personal note of one transaction; an empty note removes it.
  Only offered to tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "set_note",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}

  alias FinanceWeb.MCP.Helpers

  schema do
    field(:transaction_id, :integer, required: true, description: "Transaction id")
    field(:note, :string, required: true, description: "New note text, empty to remove")
  end

  @impl true
  def execute(%{transaction_id: id, note: note}, frame) do
    note = if String.trim(note) == "", do: nil, else: note
    Helpers.update_transaction(Helpers.scope(frame), id, fn _t -> %{notes: note} end, frame)
  end
end
