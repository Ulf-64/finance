defmodule Finance.Payments.PaymentTemplate do
  @moduledoc """
  A reusable credit transfer. Templates prefill the payment form; they are
  never sent to the bank themselves.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Payments.PaymentTemplateGroup

  @payment_types ~w(SEPA INST_SEPA)

  schema "payment_templates" do
    field :name, :string
    field :payment_type, :string, default: "SEPA"
    field :creditor_name, :string
    field :creditor_iban, :string
    field :creditor_bic, :string
    field :amount, :decimal
    field :currency, :string, default: "EUR"
    field :remittance, :string
    field :end_to_end_id, :string

    belongs_to :user, Finance.Accounts.User
    belongs_to :group, PaymentTemplateGroup

    timestamps()
  end

  @required ~w(name creditor_name creditor_iban)a
  @fields ~w(name group_id payment_type creditor_name creditor_iban creditor_bic
             amount currency remittance end_to_end_id)a

  def changeset(template, attrs) do
    template
    |> cast(attrs, @fields)
    |> update_change(:name, &normalize_blank/1)
    |> update_change(:creditor_iban, &normalize_iban/1)
    |> update_change(:creditor_bic, &normalize_blank/1)
    |> update_change(:remittance, &normalize_blank/1)
    |> validate_required(@required)
    |> validate_inclusion(:payment_type, @payment_types)
    |> validate_number(:amount, greater_than: 0)
    |> validate_format(:creditor_iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message: "muss eine gültige IBAN sein"
    )
    |> validate_length(:creditor_name, min: 1, max: 140)
    |> foreign_key_constraint(:group_id)
  end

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
