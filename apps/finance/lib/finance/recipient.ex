defmodule Finance.Recipient do
  @moduledoc """
  A saved recipient for payment autocomplete.

  The list is filled automatically from sent payments and templates and can be
  maintained manually. A recipient is unique per user and IBAN.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "recipients" do
    field :name, :string
    field :iban, :string
    field :bic, :string

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @fields ~w(name iban bic)a

  def changeset(recipient, attrs) do
    recipient
    |> cast(attrs, @fields)
    |> update_change(:name, &normalize_blank/1)
    |> update_change(:iban, &normalize_iban/1)
    |> update_change(:bic, &normalize_blank/1)
    |> validate_required([:name, :iban])
    |> validate_format(:iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message: "muss eine gültige IBAN sein"
    )
    |> validate_length(:name, max: 140)
    |> unique_constraint(:iban,
      name: :recipients_user_id_iban_index,
      message: "ist bereits gespeichert"
    )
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
