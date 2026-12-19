defmodule Finance.Repo.Migrations.AddMonthlyLimitToTransactionGroups do
  use Ecto.Migration

  @moduledoc """
  Adds a per-category monthly spending budget. Nullable — groups without a
  budget continue to behave as before, the new column is only consulted by
  the budget widget on `/reports` and the category form.

  Kept as a column on `transaction_groups` rather than a separate `budgets`
  table because a category has 0 or 1 budget, the budget never historicizes,
  and there are no per-period overrides. If those needs surface, refactor
  into a dedicated table.
  """

  def change do
    alter table(:transaction_groups) do
      add :monthly_limit, :decimal, precision: 15, scale: 2
    end
  end
end
