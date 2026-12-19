defmodule Finance.Banking.AccountBalance do
  @moduledoc """
  A point-in-time balance snapshot written by a provider sync.

  Kept separately from `Finance.Account.balance` because the account row only
  stores the latest value. Snapshots are what a balance chart needs.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "account_balances" do
    field :balance, :decimal
    field :available_balance, :decimal
    field :currency, :string
    field :captured_at, :utc_datetime

    belongs_to :account, Finance.Account

    timestamps()
  end

  def changeset(balance, attrs) do
    balance
    |> cast(attrs, [:balance, :available_balance, :currency, :captured_at])
    |> validate_required([:captured_at])
  end
end
