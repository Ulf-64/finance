defmodule Finance.Repo.Migrations.CreateTransactionGroups do
  use Ecto.Migration

  def change do
    create table(:transaction_groups) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps()
    end

    create unique_index(:transaction_groups, [:name])

    alter table(:transactions) do
      add :group_id, references(:transaction_groups, on_delete: :nilify_all)
    end

    create index(:transactions, [:group_id])
  end
end
