defmodule Finance.DirectDebits.Mandate do
  @moduledoc """
  A SEPA direct debit mandate the user holds as creditor.

  The user collects money from the debtor, so the row carries the user's
  creditor ID and the debtor's account details. A mandate is unique per
  creditor ID and mandate reference.
  """

  use Ecto.Schema
  import Ecto.Changeset

  # SEPA sequence types: first, recurring, final, one-off.
  @sequence_types ~w(FRST RCUR FNAL OOFF)
  @local_instruments ~w(CORE B2B)

  schema "direct_debit_mandates" do
    field :creditor_id, :string
    field :mandate_reference, :string
    field :debtor_name, :string
    field :debtor_iban, :string
    field :debtor_bic, :string
    field :mandate_date, :date
    field :sequence_type, :string, default: "RCUR"
    field :local_instrument, :string, default: "CORE"
    field :active, :boolean, default: true

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @required ~w(creditor_id mandate_reference debtor_name debtor_iban mandate_date)a
  @fields ~w(creditor_id mandate_reference debtor_name debtor_iban debtor_bic mandate_date
             sequence_type local_instrument active)a

  def changeset(mandate, attrs) do
    mandate
    |> cast(attrs, @fields)
    |> update_change(:creditor_id, &normalize/1)
    |> update_change(:mandate_reference, &normalize/1)
    |> update_change(:debtor_name, &normalize/1)
    |> update_change(:debtor_iban, &normalize_iban/1)
    |> update_change(:debtor_bic, &normalize/1)
    |> update_change(:sequence_type, &normalize/1)
    |> update_change(:local_instrument, &normalize/1)
    |> validate_required(@required)
    |> validate_format(:debtor_iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message: "muss eine gültige IBAN sein"
    )
    |> validate_format(:creditor_id, ~r/^[A-Za-z]{2}[0-9]{2}[A-Za-z0-9]{3}[A-Za-z0-9]+$/,
      message: "muss eine gültige Gläubiger-ID sein"
    )
    |> validate_inclusion(:sequence_type, @sequence_types)
    |> validate_inclusion(:local_instrument, @local_instruments)
    |> validate_length(:mandate_reference, max: 35)
    |> validate_length(:debtor_name, max: 70)
    |> unique_constraint(:mandate_reference,
      name: :direct_debit_mandates_user_id_creditor_id_mandate_reference_index,
      message: "ist bereits gespeichert"
    )
  end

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
