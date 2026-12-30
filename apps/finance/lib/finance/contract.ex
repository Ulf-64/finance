defmodule Finance.Contract do
  @moduledoc """
  A manually curated series of bookings that belong to the same recurring
  agreement — an insurance policy, a mobile plan, a gym membership.

  Exists because automatic detection groups by counterparty text, and real
  contracts don't cooperate: an insurer shows up as
  `Allianz Vers.-AG RG 4711` one year and `ALLIANZ VERSICHERUNGS-AG 0815`
  the next, so `Finance.Transactions.SubscriptionDetector` never sees them
  as one series. Here the user decides what belongs together.

  `counterparty` is prefilled from the first assigned booking and only drives
  the suggestion list — membership itself is always explicit, via
  `contract_transactions`.

  The analysis fields are written by `Finance.Contracts.Actions.AnalyzeContracts`.
  A `nil` `last_analyzed_at` marks the contract as queued for that agent.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Transaction

  @trends ~w(rising falling stable unknown)
  @notice_bases ~w(term_end month_end)

  schema "contracts" do
    field :name, :string
    field :counterparty, :string

    # Notice terms, all optional; see Finance.Contracts.Deadline.
    field :ends_on, :date
    field :notice_months, :integer
    field :notice_basis, :string, default: "term_end"
    field :renewal_months, :integer

    field :last_analyzed_at, :utc_datetime
    field :cadence, :string
    field :occurrences, :integer
    field :latest_amount, :decimal
    field :previous_amount, :decimal
    field :latest_delta_pct, :float
    field :trend, :string
    field :notified_transaction_id, :id

    belongs_to :user, Finance.Accounts.User

    many_to_many :transactions, Transaction,
      join_through: "contract_transactions",
      on_replace: :delete

    timestamps()
  end

  @doc """
  Changeset for the user-editable part. `user_id` is set explicitly when
  building the struct, never cast.
  """
  def changeset(contract, attrs) do
    contract
    |> cast(attrs, [
      :name,
      :counterparty,
      :ends_on,
      :notice_months,
      :notice_basis,
      :renewal_months
    ])
    |> update_change(:name, &trim/1)
    |> update_change(:counterparty, &trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
    |> validate_number(:notice_months, greater_than_or_equal_to: 0, less_than_or_equal_to: 60)
    |> validate_number(:renewal_months, greater_than: 0, less_than_or_equal_to: 120)
    |> validate_inclusion(:notice_basis, @notice_bases)
    |> validate_term_end()
    # Reported on `:name` rather than the composite's first field, so the form
    # shows the message next to the input the user actually typed into.
    |> unique_constraint(:name,
      name: :contracts_user_id_name_index,
      message: "ein Vertrag mit diesem Namen existiert bereits"
    )
  end

  # A notice "to the end of the term" needs a term end to count back from.
  defp validate_term_end(changeset) do
    if get_field(changeset, :notice_basis) == "term_end" and
         get_field(changeset, :notice_months) != nil and get_field(changeset, :ends_on) == nil do
      add_error(changeset, :ends_on, "für eine Frist zum Laufzeitende nötig")
    else
      changeset
    end
  end

  @doc """
  Changeset for the agent-written analysis result. Separate from
  `changeset/2` so an analysis run can never touch user-entered data.
  """
  def analysis_changeset(contract, attrs) do
    contract
    |> cast(attrs, [
      :last_analyzed_at,
      :cadence,
      :occurrences,
      :latest_amount,
      :previous_amount,
      :latest_delta_pct,
      :trend,
      :notified_transaction_id
    ])
    |> validate_inclusion(:trend, @trends)
  end

  defp trim(nil), do: nil
  defp trim(value) when is_binary(value), do: String.trim(value)
end
