defmodule Finance.Transaction do
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Account
  alias Finance.TransactionGroup

  schema "transactions" do
    field :booking_date, :date
    field :value_date, :date
    field :status, :string
    field :payer, :string
    field :payee, :string
    field :purpose, :string
    # Set by Finance.Merchants.Assignments; nil uses the counterparty.
    field :merchant, :string
    field :transaction_type, :string
    field :iban, :string
    field :amount, :decimal
    field :creditor_id, :string
    field :mandate_reference, :string
    field :customer_reference, :string
    field :notes, :string
    field :checked, :boolean, default: false
    field :tags, {:array, :string}, default: []
    field :category_source, :string

    # Split model (SPECIFICATION.md §8.5). 0 = normal booking, 1 = parent
    # ("Klammer", never counted in sums), 2 = part. Parts point at their
    # parent through `split_key`; parents carry their own id there.
    field :splitted, :integer, default: 0
    field :split_key, :integer

    # Provider-synced fields (see `Finance.Banking`). Not cast from user input.
    field :external_id, :string

    # The booking currency. `amount` is always the amount the bank booked —
    # it is never converted (SPECIFICATION.md §6.11.2).
    field :currency, :string

    field :end_to_end_reference, :string
    field :purpose_code, :string

    # Foreign-currency side of the booking, named after the SWIFT fields:
    # `original_amount`/`original_currency` = OCMT, `exchange_rate` = EXCH,
    # `charges`/`charges_currency` = CHGS, `compensation_amount` =
    # `compensation_currency` = COAM, `original_eur_amount` = OAMT.
    field :original_amount, :decimal
    field :original_currency, :string
    field :exchange_rate, :decimal
    field :charges, :decimal
    field :charges_currency, :string
    field :compensation_amount, :decimal
    field :compensation_currency, :string
    field :original_eur_amount, :decimal

    field :raw, :map

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Account
    belongs_to :group, TransactionGroup
    has_many :parts, __MODULE__, foreign_key: :split_key, references: :id

    timestamps()
  end

  @doc "True for the bracket row of a split booking (excluded from sums)."
  def split_parent?(%__MODULE__{splitted: 1}), do: true
  def split_parent?(_), do: false

  @doc "True for a part of a split booking."
  def split_part?(%__MODULE__{splitted: 2}), do: true
  def split_part?(_), do: false

  @doc """
  Readable foreign-currency note for the purpose
  (SPECIFICATION.md §6.11.2): `Originalbetrag: 50,00 USD, Wechselkurs: 1,08`.

  Returns `nil` when there is no original amount, when original and booked
  amount are equal, or when the derived rate is 0, 1 or −1 — exactly the
  cases where the note adds no information. The rate comes from the stored
  `exchange_rate` when present, otherwise from original ÷ booked amount.
  """
  @spec fx_note(map()) :: String.t() | nil
  def fx_note(%{original_amount: nil}), do: nil

  def fx_note(%{original_amount: %Decimal{} = original} = transaction) do
    booked = transaction.amount
    rate = booked && (transaction[:exchange_rate] || rate_from(original, booked))

    cond do
      is_nil(booked) or is_nil(transaction.original_currency) ->
        nil

      is_nil(rate) ->
        nil

      Decimal.equal?(Decimal.abs(original), Decimal.abs(booked)) ->
        nil

      Decimal.equal?(rate, 0) ->
        nil

      true ->
        text = "Originalbetrag: " <> Finance.Money.format(original, transaction.original_currency)

        if Decimal.equal?(Decimal.abs(rate), 1) do
          text
        else
          text <> ", Wechselkurs: " <> Finance.Money.format_rate(rate)
        end
    end
  end

  def fx_note(_), do: nil

  defp rate_from(original, %Decimal{} = booked) do
    if Decimal.equal?(booked, 0) do
      nil
    else
      original
      |> Decimal.abs()
      |> Decimal.div(Decimal.abs(booked))
      |> Decimal.round(4)
    end
  end

  @fields ~w(
    booking_date
    value_date
    status
    payer
    payee
    purpose
    transaction_type
    iban
    amount
    creditor_id
    mandate_reference
    customer_reference
    notes
    checked
    tags
    group_id
    account_id
  )a

  def changeset(transaction, attrs) do
    transaction
    |> cast(pre_normalize_tags(attrs), @fields)
    |> validate_required([:booking_date, :amount])
    |> foreign_key_constraint(:group_id)
    |> foreign_key_constraint(:account_id)
  end

  # Tags arrive from forms as a comma-separated string OR as an array.
  # We normalize *before* `cast/3` because `cast` won't coerce a string into
  # `{:array, :string}`. Output: trimmed, deduped (first-seen order),
  # empties dropped. The UI accepts forgiving input (stray commas, spaces,
  # repeats) and the DB stays canonical.
  defp pre_normalize_tags(attrs) do
    cond do
      Map.has_key?(attrs, "tags") -> Map.put(attrs, "tags", normalize_tag_value(attrs["tags"]))
      Map.has_key?(attrs, :tags) -> Map.put(attrs, :tags, normalize_tag_value(attrs[:tags]))
      true -> attrs
    end
  end

  defp normalize_tag_value(nil), do: []

  defp normalize_tag_value(tags) when is_binary(tags) do
    tags |> String.split(",") |> normalize_tag_value()
  end

  defp normalize_tag_value(tags) when is_list(tags) do
    tags
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end
end
