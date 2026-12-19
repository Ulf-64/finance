defmodule Finance.Account do
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Transaction

  # Manual account types, modelled on MoneyMoney's AccountType enum
  # (SPECIFICATION.md §6.2). Providers may still write free-form labels through
  # `banking_changeset/2`; the manual form restricts the choice to this list.
  @account_types ~w(
    Girokonto
    Sparkonto
    Kreditkarte
    Kredit
    PayPal
    Bargeld
    Depot
    Festgeld
    Versicherung
    Sonstiges
  )

  @doc "The account types offered in the manual account form."
  def account_types, do: @account_types

  schema "accounts" do
    field :name, :string
    field :iban, :string
    field :bank, :string
    field :balance, :decimal, default: Decimal.new(0)
    field :balance_date, :date

    # User-maintained attributes (see `changeset/2`). `type` is also written by
    # providers, but can be chosen manually for offline/cash accounts.
    field :type, :string
    field :owner, :string
    field :overdraft_limit, :decimal
    field :closed, :boolean, default: false
    field :icon, :string
    field :sort, :integer, default: 0
    field :perspective, :string

    # Provider-synced account metadata. Set by `Finance.Banking`, never cast
    # from user input (see `banking_changeset/2`).
    field :external_id, :string
    field :currency, :string, default: "EUR"
    field :available_balance, :decimal
    field :balance_updated_at, :utc_datetime

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :user, Finance.Accounts.User
    belongs_to :account_group, Finance.AccountGroup
    belongs_to :bank_connection, Finance.Banking.BankConnection
    has_many :transactions, Transaction
    has_many :balance_snapshots, Finance.Banking.AccountBalance

    timestamps()
  end

  @fields ~w(
    name
    iban
    bank
    balance
    balance_date
    account_group_id
    type
    owner
    overdraft_limit
    closed
    icon
    sort
    perspective
    currency
  )a

  # IBAN is optional: cash/offline accounts have none. Provider accounts may
  # have none too (see `banking_changeset/2`).
  @required ~w(name)a

  def changeset(account, attrs) do
    account
    |> cast(attrs, @fields)
    |> update_change(:iban, &normalize_iban/1)
    |> validate_required(@required)
    |> validate_length(:name, min: 1, max: 100)
    |> validate_length(:owner, max: 120)
    |> validate_length(:icon, max: 60)
    |> validate_length(:perspective, max: 60)
    |> validate_number(:sort, greater_than_or_equal_to: 0)
    |> validate_number(:overdraft_limit, greater_than_or_equal_to: 0)
    |> validate_format(:currency, ~r/^[A-Z]{3}$/,
      message: "muss ein dreibuchstabiger Währungscode sein (z.B. EUR)"
    )
    |> validate_format(:iban, ~r/^[A-Z]{2}[0-9A-Z]{13,32}$/,
      message:
        "muss eine gültige IBAN sein (Format: 2 Buchstaben Ländercode + 13–32 Ziffern/Buchstaben)"
    )
    |> unique_constraint(:iban, name: :accounts_user_id_iban_index)
    |> foreign_key_constraint(:account_group_id)
  end

  @banking_fields ~w(
    name
    iban
    bank
    balance
    balance_date
    external_id
    type
    currency
    available_balance
    balance_updated_at
  )a

  @doc """
  Changeset for accounts created/updated by a banking provider.

  Unlike `changeset/2` this does not require an IBAN: credit-card and some
  foreign accounts have none. `bank_connection_id` is set explicitly by the
  caller, never cast.
  """
  def banking_changeset(account, attrs) do
    account
    |> cast(attrs, @banking_fields)
    |> update_change(:iban, &normalize_iban/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 100)
    |> unique_constraint(:iban, name: :accounts_user_id_iban_index)
  end

  # Strip whitespace and uppercase before validation so users can paste IBANs
  # with the typical 4-character grouping ("DE15 2004 1111 ...") without
  # tripping the format validator.
  defp normalize_iban(nil), do: nil

  defp normalize_iban(iban) when is_binary(iban) do
    iban
    |> String.replace(~r/\s+/, "")
    |> String.upcase()
  end
end
