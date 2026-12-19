defmodule Finance.SentNotification do
  @moduledoc """
  One row per alert that has already been delivered, keyed by a string that
  identifies the *occasion* rather than the moment — `budget:7:2026-07`, not
  a timestamp.

  This is what lets `Finance.Notifications.run_checks/1` be triggered
  liberally (on every import, and again when classification finishes)
  without spamming: a re-run recomputes the same keys and the unique index
  rejects them.

  Same reasoning as `Finance.Contract`'s `notified_transaction_id`, just
  generalized over the alert types that have no natural anchor row.
  """
  use Ecto.Schema

  schema "sent_notifications" do
    field :key, :string

    belongs_to :user, Finance.Accounts.User

    timestamps(updated_at: false)
  end
end
