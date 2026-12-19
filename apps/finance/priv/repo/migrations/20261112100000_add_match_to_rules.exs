defmodule Finance.Repo.Migrations.AddMatchToRules do
  use Ecto.Migration

  # How a rule combines its conditions: "all" (AND) or "any" (OR).
  # Existing rules keep their AND semantics via the default.
  def change do
    alter table(:rules) do
      add :match, :string, null: false, default: "all"
    end
  end
end
