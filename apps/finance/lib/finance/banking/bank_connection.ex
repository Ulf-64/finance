defmodule Finance.Banking.BankConnection do
  @moduledoc """
  A PSD2 consent/session with one bank, obtained through an aggregation
  provider (see `Finance.Banking.Source`).

  The connection owns the provider session id and the consent expiry. Bank
  credentials are never stored here — the customer authenticates directly with
  the bank, and the provider only returns a session that can read the accounts
  the customer approved.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(pending active expired denied error revoked)

  schema "bank_connections" do
    field :provider, :string
    field :provider_session_id, :string
    field :institution_id, :string
    field :aspsp_name, :string
    field :aspsp_country, :string
    field :state, :string
    field :status, :string, default: "pending"
    field :consent_valid_until, :utc_datetime
    field :last_consent_reminder_at, :utc_datetime
    field :last_synced_at, :utc_datetime
    field :last_error, :string
    field :metadata, :map, default: %{}

    belongs_to :user, Finance.Accounts.User
    has_many :accounts, Finance.Account, foreign_key: :bank_connection_id

    timestamps()
  end

  def statuses, do: @statuses

  @doc "Changeset for starting a new connection (the row exists before the redirect)."
  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:provider, :institution_id, :aspsp_name, :aspsp_country, :state, :metadata])
    |> validate_required([:provider])
  end

  @doc "Changeset for the provider's answer to a completed authorization."
  def complete_changeset(connection, attrs) do
    connection
    |> cast(attrs, [
      :provider_session_id,
      :status,
      :consent_valid_until,
      :last_consent_reminder_at,
      :last_error,
      :state
    ])
    |> validate_inclusion(:status, @statuses)
  end

  @doc "Changeset for sync bookkeeping and error states."
  def sync_changeset(connection, attrs) do
    connection
    |> cast(attrs, [:last_synced_at, :last_consent_reminder_at, :last_error, :status])
    |> validate_inclusion(:status, @statuses)
  end
end
