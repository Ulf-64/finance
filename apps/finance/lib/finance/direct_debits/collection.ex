defmodule Finance.DirectDebits.Collection do
  @moduledoc """
  One SEPA direct debit the user collects from a debtor.

  The mandate details are copied onto the row, so the export and the history
  stay correct after the mandate changes or is deleted. Collections start as
  drafts and are marked `exported` once a pain.008 file was written for them.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Account
  alias Finance.DirectDebits.Mandate

  @sequence_types ~w(FRST RCUR FNAL OOFF)
  @local_instruments ~w(CORE B2B)

  schema "direct_debit_collections" do
    field :creditor_id, :string
    field :mandate_reference, :string
    field :mandate_date, :date
    field :debtor_name, :string
    field :debtor_iban, :string
    field :debtor_bic, :string
    field :sequence_type, :string, default: "RCUR"
    field :local_instrument, :string, default: "CORE"

    field :amount, :decimal
    field :currency, :string, default: "EUR"
    field :remittance, :string
    field :end_to_end_id, :string
    field :collection_date, :date

    field :status, :string, default: "draft"
    field :exported_at, :utc_datetime

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Account
    belongs_to :mandate, Mandate

    timestamps()
  end

  @required ~w(account_id mandate_id creditor_id mandate_reference mandate_date debtor_name
               debtor_iban amount collection_date)a
  @fields ~w(account_id mandate_id creditor_id mandate_reference mandate_date debtor_name
             debtor_iban debtor_bic sequence_type local_instrument amount currency remittance
             end_to_end_id collection_date)a

  @doc """
  Changeset for a collection. `Finance.DirectDebits` fills the mandate
  snapshot, so the form only submits the payment parts.
  """
  def changeset(collection, attrs) do
    collection
    |> cast(attrs, @fields)
    |> update_change(:debtor_iban, &normalize_iban/1)
    |> update_change(:debtor_bic, &normalize/1)
    |> update_change(:remittance, &normalize/1)
    |> update_change(:end_to_end_id, &normalize/1)
    |> update_change(:creditor_id, &normalize/1)
    |> update_change(:mandate_reference, &normalize/1)
    |> validate_required(@required)
    |> validate_inclusion(:sequence_type, @sequence_types)
    |> validate_inclusion(:local_instrument, @local_instruments)
    |> validate_number(:amount, greater_than: 0)
    |> validate_format(:debtor_iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message: "muss eine gültige IBAN sein"
    )
    |> validate_length(:debtor_name, max: 70)
    |> validate_length(:remittance, max: 140)
    |> validate_length(:end_to_end_id, max: 35)
    |> validate_length(:mandate_reference, max: 35)
    |> foreign_key_constraint(:account_id)
  end

  @doc "Returns true while the collection has not been exported yet."
  def draft?(%__MODULE__{status: "draft"}), do: true
  def draft?(%__MODULE__{}), do: false

  defp normalize(nil), do: nil

  defp normalize(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize(value), do: value

  defp normalize_iban(nil), do: nil

  defp normalize_iban(iban) when is_binary(iban) do
    iban |> String.replace(~r/\s+/, "") |> String.upcase()
  end

  defp normalize_iban(value), do: value
end
