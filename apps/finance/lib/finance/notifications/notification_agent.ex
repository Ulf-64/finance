defmodule Finance.Notifications.NotificationAgent do
  @moduledoc """
  Jido agent that runs `Finance.Notifications.Actions.RunChecks` in the
  background when triggered via the `run_notification_checks` signal.
  """

  use Jido.Agent,
    name: "notifications",
    schema: [],
    signal_routes: [
      {"run_notification_checks", Finance.Notifications.Actions.RunChecks}
    ]

  @id "notifications"

  def id, do: @id
end
