defmodule Finance.Repo.Migrations.AddTagsToTransactions do
  use Ecto.Migration

  @moduledoc """
  Adds a free-form `tags` array column to transactions for personal
  secondary classification ("Urlaub 2026", "Geburtstag X", "Reisekosten").
  Distinct from the ML-driven `group_id` category — tags are user-owned,
  many-per-tx, no behavior beyond filtering.

  Array column (vs. join table) chosen because:
    * Tag sets per tx are small (typically 0–3)
    * No tag-level metadata needed
    * Replace-all semantics map cleanly to a form

  No index on `tags`: SQLite stores the array as JSON text, so a plain B-tree
  index cannot answer "does this array contain that tag". The tag filter uses
  `json_each` and scans; with a personal transaction volume that is cheap, and
  a real index would need an FTS or a join table.
  """

  def change do
    alter table(:transactions) do
      add :tags, {:array, :string}, default: [], null: false
    end
  end
end
