defmodule Finance.NotificationSetting do
  @moduledoc """
  Per-user switches for the push alerts sent by `Finance.Notifications`.

  Only the *what*, not the *where* — the Telegram bot token and chat id stay
  in the environment (`Finance.Notifier.Telegram`), because they're
  deployment configuration rather than a user preference.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "notification_settings" do
    field :budget_alerts, :boolean, default: true
    field :anomaly_alerts, :boolean, default: true
    field :subscription_alerts, :boolean, default: true
    field :liquidity_alerts, :boolean, default: true
    field :liquidity_threshold, :decimal, default: Decimal.new(0)
    field :contract_deadline_alerts, :boolean, default: true
    field :contract_reminder_days, :integer, default: 30

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @fields ~w(
    budget_alerts
    anomaly_alerts
    subscription_alerts
    liquidity_alerts
    liquidity_threshold
    contract_deadline_alerts
    contract_reminder_days
  )a

  def changeset(setting, attrs) do
    setting
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:contract_reminder_days, greater_than: 0, less_than_or_equal_to: 365)
    |> unique_constraint(:user_id)
  end
end
