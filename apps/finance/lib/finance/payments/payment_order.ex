defmodule Finance.Payments.PaymentOrder do
  @moduledoc """
  One SEPA credit transfer or an internal transfer between two own accounts,
  initiated through a PSD2 or FinTS provider.

  The row is written before the user is sent to the bank, so the callback can
  identify the payment by its `state`. `status` mirrors the provider's payment
  status (`RCVD`, `ACTC`, `ACSC`, `RJCT`, …); `final_status` marks states after
  which polling stops.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Account
  alias Finance.Banking.BankConnection

  @payment_types ~w(SEPA INST_SEPA INTERNAL INST_INTERNAL)
  @internal_types ~w(INTERNAL INST_INTERNAL)
  @instant_types ~w(INST_SEPA INST_INTERNAL)

  # States in which the provider no longer changes the payment.
  @final_statuses ~w(ACCC ACSC ACWC ACWP RJCT CNCL)

  schema "payment_orders" do
    field :provider, :string
    field :provider_payment_id, :string
    field :aspsp_name, :string
    field :aspsp_country, :string
    field :state, :string

    field :payment_type, :string, default: "SEPA"
    field :debtor_iban, :string
    field :creditor_name, :string
    field :creditor_iban, :string
    field :creditor_bic, :string
    field :amount, :decimal
    field :currency, :string, default: "EUR"
    field :remittance, :string
    field :end_to_end_id, :string
    field :requested_execution_date, :date

    field :status, :string, default: "created"
    field :status_reason, :string
    field :authorization_url, :string
    field :final_status, :boolean, default: false
    field :raw, :map

    # Set when the order is handed to the provider; nil while it is a draft.
    field :batch_id, :string
    field :sent_at, :utc_datetime

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Account
    belongs_to :target_account, Account
    belongs_to :bank_connection, BankConnection

    timestamps()
  end

  @required ~w(creditor_name creditor_iban amount)a
  @fields ~w(account_id payment_type target_account_id creditor_name
             creditor_iban creditor_bic amount currency remittance requested_execution_date)a

  @doc """
  Changeset for a user-submitted transfer. Provider fields are set by
  `Finance.Payments`, never cast from user input.
  """
  def changeset(order, attrs) do
    order
    |> cast(attrs, @fields)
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
  end

  @doc """
  Changeset for changing a scheduled transfer at the bank: amount, execution
  date (after `today`) and remittance information. The payee stays.
  """
  def scheduled_change_changeset(order, attrs, %Date{} = today) do
    order
    |> cast(attrs, [:amount, :requested_execution_date, :remittance])
    |> update_change(:remittance, &normalize_blank/1)
    |> validate_required([:amount, :requested_execution_date, :remittance])
    |> validate_number(:amount, greater_than: 0)
    |> validate_change(:amount, fn :amount, amount ->
      if Decimal.equal?(amount, Decimal.round(amount, 2)),
        do: [],
        else: [amount: "höchstens zwei Nachkommastellen"]
    end)
    |> validate_change(:requested_execution_date, fn :requested_execution_date, date ->
      if Date.after?(date, today),
        do: [],
        else: [requested_execution_date: "muss nach heute liegen"]
    end)
    |> validate_length(:remittance, max: 140)
  end

  @doc "Changeset for status updates coming from the provider."
  def provider_changeset(order, attrs) do
    order
    |> cast(attrs, [
      :provider,
      :provider_payment_id,
      :bank_connection_id,
      :aspsp_name,
      :aspsp_country,
      :state,
      :status,
      :status_reason,
      :authorization_url,
      :final_status,
      :raw,
      :batch_id,
      :sent_at
    ])
    |> final_status_from_status()
  end

  @doc "Returns true while the order still sits in the outbox."
  def draft?(%__MODULE__{status: "draft"}), do: true
  def draft?(%__MODULE__{}), do: false

  @doc """
  Returns true for a transfer between two of the user's own accounts.

  It is a separate payment type (`INTERNAL`, `INST_INTERNAL`), not a variant
  of a regular credit transfer — even though both use the same bank channel.
  """
  def internal?(%__MODULE__{payment_type: type}), do: type in @internal_types

  @doc "Returns true for instant payments (`INST_SEPA`, `INST_INTERNAL`)."
  def instant?(%__MODULE__{payment_type: type}), do: type in @instant_types

  @doc """
  Returns true once the provider reported a final state. Uses the stored flag
  when present, otherwise the status code.
  """
  def final?(%__MODULE__{final_status: true}), do: true
  def final?(%__MODULE__{status: status}), do: final_status?(status)

  @doc "Returns true for provider statuses after which nothing changes anymore."
  def final_status?(status), do: status in @final_statuses

  @doc "Statuses that count as successful."
  def accepted?(%__MODULE__{status: status}), do: status in ~w(ACCC ACSC ACWC ACWP ACPT)

  @doc "Statuses that count as failed."
  def failed?(%__MODULE__{status: status}), do: status in ~w(RJCT CNCL)

  defp final_status_from_status(changeset) do
    case get_field(changeset, :status) do
      status when status in @final_statuses -> put_change(changeset, :final_status, true)
      _ -> changeset
    end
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
