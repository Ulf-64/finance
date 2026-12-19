defmodule Finance.Payments.StandingOrderWorker do
  @moduledoc """
  Daily cron job that turns due standing orders into drafts in the outbox.

  The customer still sends and approves each draft at the bank; this worker
  only prepares the transfer.
  """

  use Oban.Worker, queue: :banking, max_attempts: 3

  alias Finance.StandingOrders

  @impl Oban.Worker
  def perform(_job) do
    StandingOrders.materialize_due()
    :ok
  end
end
