defmodule Finance.Payments.RefreshWorker do
  @moduledoc """
  Periodic fan-out: enqueues one `StatusWorker` per payment whose status is
  still open.

  The customer's return redirect already refreshes the payment once; this
  catches the states a bank only reports later (settled, rejected after
  posting).
  """

  use Oban.Worker, queue: :banking, max_attempts: 3

  alias Finance.Payments
  alias Finance.Payments.StatusWorker

  @impl Oban.Worker
  def perform(_job) do
    Payments.open_orders()
    |> Enum.each(fn payment_order_id ->
      %{payment_order_id: payment_order_id}
      |> StatusWorker.new()
      |> Oban.insert()
    end)

    :ok
  end
end
