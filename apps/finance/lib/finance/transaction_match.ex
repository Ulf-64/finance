defmodule Finance.TransactionMatch do
  @moduledoc """
  A user decision about a proposed pair of related bookings.

  `kind` says what the pair was proposed as (`duplicate` or `refund`),
  `status` says what the user did with it (`confirmed` or `dismissed`).
  The pair itself is always stored with the smaller transaction id first —
  see `Finance.Transactions.confirm_match/2`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Transaction

  @kinds ~w(duplicate refund)
  @statuses ~w(confirmed dismissed)

  schema "transaction_matches" do
    field :kind, :string
    field :status, :string

    belongs_to :user, Finance.Accounts.User
    belongs_to :transaction, Transaction
    belongs_to :matched_transaction, Transaction

    timestamps()
  end

  @doc false
  def kinds, do: @kinds

  @doc false
  def statuses, do: @statuses

  def changeset(match, attrs) do
    match
    |> cast(attrs, [:kind, :status, :transaction_id, :matched_transaction_id])
    |> validate_required([:kind, :status, :transaction_id, :matched_transaction_id])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint([:transaction_id, :matched_transaction_id],
      name: :transaction_matches_transaction_id_matched_transaction_id_index
    )
  end
end
