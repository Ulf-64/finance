defmodule Finance.DismissedSubscription do
  use Ecto.Schema
  import Ecto.Changeset

  schema "dismissed_subscriptions" do
    field :counterparty, :string
    field :reason, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  def changeset(record, attrs) do
    record
    |> cast(attrs, [:counterparty, :reason])
    |> validate_required([:counterparty])
    |> unique_constraint(:counterparty, name: :dismissed_subscriptions_user_id_counterparty_index)
  end
end
