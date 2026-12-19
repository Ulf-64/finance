defmodule Finance.Repo.Migrations.ExtendAccountsWithMoneyMoneyAttributes do
  use Ecto.Migration

  # Account attributes modelled on MoneyMoney (SPECIFICATION.md §6.2): owner,
  # overdraft limit, closed flag, icon, manual sort order and perspective.
  # The same ordering/visibility attributes exist for account groups (§6.2).
  def change do
    alter table(:accounts) do
      add :owner, :string
      add :overdraft_limit, :decimal, precision: 15, scale: 2
      add :closed, :boolean, null: false, default: false
      add :icon, :string
      add :sort, :integer, null: false, default: 0
      add :perspective, :string
    end

    alter table(:account_groups) do
      add :icon, :string
      add :sort, :integer, null: false, default: 0
      add :perspective, :string
      add :expanded, :boolean, null: false, default: true
      add :sidebar, :boolean, null: false, default: true
    end
  end
end
