defmodule Finance.UserSetting do
  @moduledoc """
  Per-user preferences from the settings page.

  The fields mirror the parts of MoneyMoney's settings window (§11.3) that
  have a counterpart in this web application: scheduled account refreshes,
  the session lock and the payment defaults; plus the assessment settings of
  the capital gains tax estimate.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "user_settings" do
    field :auto_refresh_accounts, :boolean, default: true

    field :lock_on_inactivity, :boolean, default: true
    field :lock_after_minutes, :integer, default: 15
    field :lock_on_hidden, :boolean, default: true

    field :save_in_outbox, :boolean, default: true
    field :send_with_double_click, :boolean, default: false

    field :tax_joint, :boolean, default: false
    field :church_tax, :string, default: "none"

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @fields ~w(
    auto_refresh_accounts
    lock_on_inactivity
    lock_after_minutes
    lock_on_hidden
    save_in_outbox
    send_with_double_click
    tax_joint
    church_tax
  )a

  def changeset(setting, attrs) do
    setting
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:lock_after_minutes, greater_than: 0, less_than_or_equal_to: 1440)
    |> validate_inclusion(:church_tax, ~w(none 8 9))
    |> unique_constraint(:user_id)
  end
end
