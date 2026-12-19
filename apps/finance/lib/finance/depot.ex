defmodule Finance.Depot do
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Holding

  schema "depots" do
    field :name, :string
    field :bank, :string
    # Set programmatically for provider-synced depots (e.g. Comdirect depotId).
    # Not part of `cast` — never user-supplied.
    field :external_id, :string

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map
    # Freistellungsauftrag at this depot's bank, in EUR.
    field :exemption_order_eur, :decimal

    belongs_to :user, Finance.Accounts.User
    has_many :holdings, Holding
    has_many :value_snapshots, Finance.DepotValueSnapshot

    timestamps()
  end

  def changeset(depot, attrs) do
    depot
    |> cast(attrs, [:name, :bank])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 100)
  end

  @doc "Changes only the Freistellungsauftrag (tax settings page)."
  def exemption_changeset(depot, attrs) do
    depot
    |> cast(attrs, [:exemption_order_eur])
    |> validate_number(:exemption_order_eur,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2000
    )
  end
end
