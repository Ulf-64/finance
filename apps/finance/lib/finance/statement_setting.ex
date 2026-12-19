defmodule Finance.StatementSetting do
  @moduledoc """
  Per-account settings for electronic bank statements (SPECIFICATION.md
  §8.6.1): whether statements are retrieved, manual vs. automatic retrieval,
  interval, fixed day and the protocol.

  `next_run_on` is the scheduler's single source of truth. A missed day is
  therefore simply picked up on the next start; `retry_daily` implements the
  second rule from §8.6.1.3 — while no new statement exists, retry every day.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @intervals [1, 3, 6, 12]
  @protocols ~w(fints)

  schema "statement_settings" do
    field :enabled, :boolean, default: false
    field :automatic, :boolean, default: true
    field :interval_months, :integer, default: 1
    field :day_of_month, :integer, default: 1
    field :protocol, :string, default: "fints"

    field :next_run_on, :date
    field :last_run_at, :utc_datetime
    field :last_status, :string
    field :last_error, :string
    field :last_log, :string
    field :last_new_count, :integer, default: 0
    field :retry_daily, :boolean, default: false

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Finance.Account

    timestamps()
  end

  def intervals, do: @intervals
  def protocols, do: @protocols

  @fields ~w(enabled automatic interval_months day_of_month protocol)a

  def changeset(setting, attrs) do
    setting
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_inclusion(:interval_months, @intervals)
    |> validate_inclusion(:protocol, @protocols)
    |> validate_number(:day_of_month, greater_than_or_equal_to: 1, less_than_or_equal_to: 28)
    |> unique_constraint(:account_id)
    |> foreign_key_constraint(:account_id)
  end
end
