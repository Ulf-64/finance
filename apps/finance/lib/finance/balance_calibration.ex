defmodule Finance.BalanceCalibration do
  @moduledoc """
  A manual support point for the balance curve: the balance of `account` at
  the end of `date`. See `Finance.Reports.balance_at/4` for how it is used.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "balance_calibrations" do
    field :date, :date
    field :balance, :decimal

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Finance.Account

    timestamps()
  end

  # `account_id` is cast but checked against the user's accounts by the context.
  def changeset(calibration, attrs) do
    calibration
    |> cast(attrs, [:account_id, :date, :balance])
    |> validate_required([:account_id, :date, :balance])
    |> foreign_key_constraint(:account_id)
    |> unique_constraint(:date,
      name: :balance_calibrations_account_id_date_index,
      message: "für diesen Tag gibt es schon einen Stützpunkt"
    )
  end
end
