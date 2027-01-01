defmodule Finance.FirstSeenPosition do
  @moduledoc """
  The day a depot first held a security (by ISIN). Synced depots replace
  their holdings on every sync, so a holding's own `inserted_at` is only the
  last sync; this row survives it. Written by `Finance.Depots.create_holding/2`,
  never updated. Used for the Vorabpauschale of units without trade history.
  """
  use Ecto.Schema

  schema "first_seen_positions" do
    field :isin, :string
    field :first_seen_on, :date

    belongs_to :depot, Finance.Depot

    timestamps()
  end
end
