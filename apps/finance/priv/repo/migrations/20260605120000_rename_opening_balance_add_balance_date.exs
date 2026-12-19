defmodule Finance.Repo.Migrations.RenameOpeningBalanceAddBalanceDate do
  use Ecto.Migration

  def change do
    rename table(:accounts), :opening_balance, to: :balance

    alter table(:accounts) do
      add :balance_date, :date
    end
  end
end
