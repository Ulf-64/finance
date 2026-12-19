defmodule Finance.Contracts.Actions.AnalyzeContracts do
  @moduledoc """
  Works off the analysis queue for one user: picks the next contract with
  `last_analyzed_at IS NULL`, computes its price development, and re-triggers
  itself while more remain.

  One contract per invocation, mirroring
  `Finance.Transactions.Actions.ClassifyPending` — keeps each run short and
  lets the UI stream results in as they land instead of waiting for the whole
  queue.
  """

  use Jido.Action,
    name: "analyze_contracts",
    description: "Analyze the next queued contract and re-trigger if more remain.",
    schema: [
      user_id: [type: :integer, required: true, doc: "Owner of the contracts to analyze."]
    ]

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Contracts

  @impl true
  def run(%{user_id: user_id}, _context) do
    # The account can be deleted while a signal is still in flight; its
    # contracts went with it via the FK cascade, so there is nothing to do.
    case Accounts.get_user(user_id) do
      nil -> {:ok, %{analyzed: 0, done: true}}
      user -> analyze_next(Scope.for_user(user))
    end
  end

  defp analyze_next(scope) do
    case Contracts.list_pending(scope, limit: 1) do
      [] ->
        {:ok, %{analyzed: 0, done: true}}

      [contract] ->
        case Contracts.analyze(scope, contract) do
          {:ok, _updated} ->
            remaining = Contracts.count_pending(scope)
            if remaining > 0, do: Contracts.analyze_pending_async(scope)
            {:ok, %{analyzed: 1, done: remaining == 0}}

          {:error, _changeset} ->
            # Don't re-trigger: the same contract would fail again and spin the
            # loop. It stays queued and the next membership change or a manual
            # "alle neu prüfen" picks it up.
            {:ok, %{analyzed: 0, done: true}}
        end
    end
  end
end
