defmodule Finance.Notifications.Actions.RunChecks do
  @moduledoc """
  Runs every enabled alert check for one user and pushes what hasn't been
  sent yet.

  Off the request path on purpose: an import shouldn't wait on the Telegram
  API, and a failing bot shouldn't surface as a failed import.
  """

  use Jido.Action,
    name: "run_notification_checks",
    description: "Run the notification checks for one user and deliver new alerts.",
    schema: [
      user_id: [type: :integer, required: true, doc: "Owner of the data to check."]
    ]

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Notifications

  @impl true
  def run(%{user_id: user_id}, _context) do
    # The account can be deleted while a signal is still in flight; its data
    # went with it via the FK cascade, so there is nothing to check.
    case Accounts.get_user(user_id) do
      nil -> {:ok, %{sent: 0}}
      user -> {:ok, %{sent: Notifications.run_checks(Scope.for_user(user))}}
    end
  end
end
