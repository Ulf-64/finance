defmodule Finance.Repo.Migrations.CreateAccountGroups do
  use Ecto.Migration

  # Account groups as in MoneyMoney: a tree of groups (parent_id) that contains
  # accounts (accounts.account_group_id). Group names are unique among siblings.
  def change do
    create table(:account_groups) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :parent_id, references(:account_groups, on_delete: :nilify_all)
      add :name, :string, null: false

      timestamps()
    end

    create index(:account_groups, [:parent_id])

    create unique_index(:account_groups, [:user_id, "coalesce(parent_id, 0)", :name],
             name: :account_groups_user_id_parent_id_name_index
           )

    alter table(:accounts) do
      add :account_group_id, references(:account_groups, on_delete: :nilify_all)
    end

    create index(:accounts, [:account_group_id])
  end
end
