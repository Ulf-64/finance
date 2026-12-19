defmodule Finance.Repo.Migrations.AddCategorySourceToTransactions do
  use Ecto.Migration

  def change do
    alter table(:transactions) do
      # How a transaction's category was assigned: "manual", "rule", "auto"
      # (income hard-rule or ML), or NULL for legacy / never-categorized rows.
      add :category_source, :string
    end
  end
end
