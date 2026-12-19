defmodule Finance.Statement do
  @moduledoc """
  A locally archived bank statement PDF.

  The PDF lives in a per-bank directory below the configured statements root
  (`Finance.Statements.Storage`); the row keeps only metadata and the relative
  `directory`/`filename`. This follows MoneyMoney's statement archive
  (SPECIFICATION.md §5.8, §6.6): the document stays an original bank artefact,
  while the database can list, search and deduplicate it.

  A SHA-256 `digest` per user prevents storing the same PDF twice; the
  bank-specific `identifiers` add a second, protocol-level duplicate check.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "statements" do
    field :name, :string
    field :filename, :string
    field :directory, :string
    field :bank, :string
    field :content_type, :string, default: "application/pdf"
    field :byte_size, :integer
    field :digest, :string
    field :statement_date, :date
    field :fetched_at, :utc_datetime
    field :imported, :boolean, default: false
    field :visited, :boolean, default: false
    field :statement_number, :integer
    field :statement_year, :integer
    field :order_id, :integer
    field :user_order, :integer, default: 0
    field :identifiers, {:array, :string}, default: []
    field :receipt_required, :boolean, default: false
    field :receipt_code, :string
    field :receipt_sent_at, :utc_datetime
    field :source, :string

    belongs_to :user, Finance.Accounts.User
    belongs_to :account, Finance.Account

    timestamps()
  end

  @fields ~w(
    name filename directory bank content_type byte_size digest
    statement_date fetched_at imported visited statement_number statement_year
    order_id user_order identifiers receipt_required receipt_code
    receipt_sent_at source account_id
  )a

  @required ~w(name filename directory bank content_type byte_size digest source)a

  def changeset(statement, attrs) do
    statement
    |> cast(attrs, @fields)
    |> validate_required(@required)
    |> validate_length(:name, min: 1, max: 200)
    |> validate_length(:filename, min: 1, max: 255)
    |> validate_length(:bank, max: 120)
    |> validate_number(:byte_size, greater_than: 0)
    |> validate_number(:statement_number, greater_than_or_equal_to: 0)
    |> validate_number(:statement_year, greater_than_or_equal_to: 1900)
    |> validate_number(:user_order, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:account_id)
    |> unique_constraint(:digest,
      name: :statements_user_id_digest_index,
      message: "existiert bereits"
    )
  end

  @doc "Changeset for user-editable metadata (title, date and account)."
  def metadata_changeset(statement, attrs) do
    statement
    |> cast(attrs, [:name, :statement_date, :account_id, :user_order])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 200)
    |> validate_number(:user_order, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:account_id)
  end
end
