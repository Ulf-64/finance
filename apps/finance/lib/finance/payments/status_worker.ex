defmodule Finance.Payments.StatusWorker do
  @moduledoc """
  Refreshes one payment order from the provider.

  `unique` collapses repeated polling of the same order into one job per
  period, so the cron fan-out and the manual "aktualisieren" cannot stampede
  the bank's rate limits.
  """

  use Oban.Worker,
    queue: :banking,
    max_attempts: 3,
    unique: [period: 60, keys: [:payment_order_id]]

  alias Finance.Payments
  alias Finance.Payments.PaymentOrder
  alias Finance.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"payment_order_id" => id}}) do
    case Repo.get(PaymentOrder, id) do
      nil ->
        :ok

      order ->
        case Payments.refresh(order) do
          {:ok, _order} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end
end
