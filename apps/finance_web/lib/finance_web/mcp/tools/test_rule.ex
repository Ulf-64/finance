defmodule FinanceWeb.MCP.Tools.TestRule do
  @moduledoc """
  Dry-runs a rule expression (MoneyMoney rule syntax) against all of the
  user's transactions without saving anything. Returns the number of matches
  and the most recent ones, or the parse error.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "test_rule",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:expression, :string, required: true, description: "Rule expression to test")
    field(:limit, :integer, description: "Sample size (default 20, at most 200)")
  end

  @impl true
  def execute(%{expression: expression} = params, frame) do
    case Transactions.preview_rule(
           Helpers.scope(frame),
           expression,
           Helpers.limit(params[:limit], 20)
         ) do
      {:ok, %{count: count, sample: sample}} ->
        %{
          match_count: count,
          sample: Enum.map(sample, &Helpers.transaction/1),
          note: Helpers.untrusted_note()
        }
        |> Helpers.reply(frame)

      {:error, message} ->
        Helpers.error("invalid expression: #{message}", frame)
    end
  end
end
