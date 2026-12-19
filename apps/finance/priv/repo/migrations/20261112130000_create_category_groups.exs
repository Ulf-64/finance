defmodule Finance.Repo.Migrations.CreateCategoryGroups do
  use Ecto.Migration

  # Category groups as in MoneyMoney: a tree of groups (parent_id) that
  # contains categories (transaction_groups.category_group_id). Group names are
  # unique among siblings; category names stay unique per user.
  def change do
    create table(:category_groups) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :parent_id, references(:category_groups, on_delete: :nilify_all)
      add :name, :string, null: false

      timestamps()
    end

    create index(:category_groups, [:parent_id])

    create unique_index(:category_groups, [:user_id, "coalesce(parent_id, 0)", :name],
             name: :category_groups_user_id_parent_id_name_index
           )

    alter table(:transaction_groups) do
      add :category_group_id, references(:category_groups, on_delete: :nilify_all)
    end

    create index(:transaction_groups, [:category_group_id])
  end
end
