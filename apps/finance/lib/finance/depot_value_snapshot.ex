defmodule Finance.DepotValueSnapshot do
  @moduledoc """
  Daily total value of one depot, in EUR. The portfolio curve carries the last
  known value forward, so a missing day is not a zero.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Depot

  schema "depot_value_snapshots" do
    field :date, :date
    field :value_eur, :decimal

    belongs_to :depot, Depot

    timestamps()
  end

  def changeset(snapshot, attrs) do
    snapshot
    |> cast(attrs, [:date, :value_eur])
    |> validate_required([:date, :value_eur])
    |> unique_constraint([:depot_id, :date])
  end
end
