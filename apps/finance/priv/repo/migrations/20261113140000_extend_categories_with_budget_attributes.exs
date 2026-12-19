defmodule Finance.Repo.Migrations.ExtendCategoriesWithBudgetAttributes do
  use Ecto.Migration

  def change do
    # `monthly_limit` was the limit of a monthly budget; budgets now carry an
    # interval, so the amount is period-independent.
    rename table(:transaction_groups), :monthly_limit, to: :budget_amount

    alter table(:transaction_groups) do
      add :budget_interval, :string, null: false, default: "monthly"

      # MoneyMoney's `applyToAccount`: the budget only counts this account.
      add :apply_to_account_id, references(:accounts, on_delete: :nilify_all)

      add :color, :string

      # MoneyMoney's `showInReports` / `showInDiagrams`.
      add :show_in_reports, :boolean, null: false, default: true
      add :show_in_diagrams, :boolean, null: false, default: true
    end

    alter table(:category_groups) do
      add :color, :string
    end

    create index(:transaction_groups, [:apply_to_account_id])
  end
end
