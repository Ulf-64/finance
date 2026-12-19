defmodule Finance.Payments.FintsSyncWorker do
  @moduledoc """
  Refreshes a FinTS account shortly after a transfer was sent.

  The transfer flow caches the PIN, so the worker can run without a prompt.
  It uses the regular native sync; `Finance.Banking.LedgerImport` then
  enqueues `FintsReconcileWorker` to match the new booking.

  Jobs that would need a PIN or a TAN are cancelled instead of retried:
  a background job cannot show a challenge, and retrying would send repeated
  push notifications to the customer.
  """

  use Oban.Worker,
    queue: :banking,
    max_attempts: 3,
    unique: [period: 300, keys: [:user_id, :profile]]

  alias Finance.Accounts.{Scope, User}
  alias Finance.Banking
  alias Finance.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id, "profile" => profile}}) do
    case Repo.get(User, user_id) do
      %User{} = user ->
        user
        |> Scope.for_user()
        |> Banking.sync_fints(profile)
        |> handle_result()

      nil ->
        {:cancel, :user_missing}
    end
  end

  defp handle_result({:ok, _summary}), do: :ok
  defp handle_result({:error, :pin_required}), do: {:cancel, :pin_required}
  defp handle_result({:error, :missing_product_id}), do: {:cancel, :missing_product_id}
  defp handle_result({:error, :missing_state}), do: {:cancel, :missing_state}
  defp handle_result({:error, :unknown_profile}), do: {:cancel, :unknown_profile}
  defp handle_result({:error, {:tan_required, _challenge}}), do: {:cancel, :tan_required}
  defp handle_result({:error, reason}), do: {:error, reason}
end
