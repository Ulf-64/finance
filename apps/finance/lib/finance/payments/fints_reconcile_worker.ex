defmodule Finance.Payments.FintsReconcileWorker do
  @moduledoc """
  Reconciles open FinTS payment orders against transactions that are already in
  the ledger.

  This worker deliberately does not contact the bank: the regular bank sync
  imports the statement, then this job matches the booked transaction. That
  keeps reconciliation free of TAN prompts.
  """

  use Oban.Worker,
    queue: :banking,
    max_attempts: 3,
    unique: [period: 60, keys: [:user_id]]

  alias Finance.Payments

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id}}) do
    Payments.reconcile_pending_fints(user_id)
    :ok
  end
end
