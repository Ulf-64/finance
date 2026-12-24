defmodule Finance.Payments.StandingOrder do
  @moduledoc """
  A standing order.

  A `"local"` order is managed here: when a due date arrives the
  `Finance.Payments.StandingOrderWorker` creates a draft in the outbox; sending
  it stays an explicit user decision with bank approval. A `"bank"` order is
  read from the bank via FinTS (`HKCDB`); the bank executes it, so it is
  read-only here and never produces drafts.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @intervals ~w(weekly monthly quarterly half_yearly yearly)
  @payment_types ~w(SEPA INST_SEPA)

  schema "standing_orders" do
    field :payment_type, :string, default: "SEPA"
    field :creditor_name, :string
    field :creditor_iban, :string
    field :creditor_bic, :string
    field :amount, :decimal
    field :currency, :string, default: "EUR"
    field :remittance, :string
    field :end_to_end_id, :string

    field :interval, :string, default: "monthly"
    field :next_due_on, :date
    field :anchor_on, :date
    field :end_on, :date
    field :active, :boolean, default: true
    field :source, :string, default: "local"
    field :external_id, :string

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Finance.Account

    timestamps()
  end

  @required ~w(account_id creditor_name creditor_iban amount interval next_due_on)a
  @fields ~w(account_id payment_type creditor_name creditor_iban creditor_bic amount
             currency remittance end_to_end_id interval next_due_on end_on active)a

  def changeset(order, attrs) do
    order
    |> cast(attrs, @fields)
    |> update_change(:creditor_iban, &normalize_iban/1)
    |> update_change(:creditor_bic, &normalize_blank/1)
    |> update_change(:remittance, &normalize_blank/1)
    |> put_anchor()
    |> validate_required(@required)
    |> validate_inclusion(:payment_type, @payment_types)
    |> validate_inclusion(:interval, @intervals)
    |> validate_number(:amount, greater_than: 0)
    |> validate_format(:creditor_iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message: "muss eine gültige IBAN sein"
    )
    |> validate_length(:creditor_name, min: 1, max: 140)
    |> foreign_key_constraint(:account_id)
  end

  def intervals, do: @intervals

  @doc "Changeset for an order read from the bank; source and id are set here."
  def bank_changeset(order, attrs) do
    order
    |> changeset(attrs)
    |> put_change(:source, "bank")
    |> put_change(:external_id, attrs.external_id)
    # The bank's first execution date anchors the schedule, not the next one.
    |> put_change(:anchor_on, attrs.anchor_on)
    |> unique_constraint([:account_id, :external_id])
  end

  def bank?(%__MODULE__{source: source}), do: source == "bank"

  # A user-set due date (or interval) starts a new schedule.
  defp put_anchor(changeset) do
    if get_change(changeset, :next_due_on) || get_change(changeset, :interval) ||
         is_nil(get_field(changeset, :anchor_on)) do
      put_change(changeset, :anchor_on, get_field(changeset, :next_due_on))
    else
      changeset
    end
  end

  def interval_label("weekly"), do: "wöchentlich"
  def interval_label("monthly"), do: "monatlich"
  def interval_label("quarterly"), do: "vierteljährlich"
  def interval_label("half_yearly"), do: "halbjährlich"
  def interval_label("yearly"), do: "jährlich"
  def interval_label(other), do: other

  defp normalize_iban(nil), do: nil

  defp normalize_iban(iban) when is_binary(iban) do
    iban |> String.replace(~r/\s+/, "") |> String.upcase()
  end

  defp normalize_blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_blank(value), do: value
end
