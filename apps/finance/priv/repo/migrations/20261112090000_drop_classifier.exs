defmodule Finance.Repo.Migrations.DropClassifier do
  use Ecto.Migration

  @moduledoc """
  Removes the storage of the retired embedding classifier: the learned
  corrections and the per-category label descriptions it embedded.
  Categorization is rule-based only now.
  """

  def up do
    drop table(:classifier_corrections)

    alter table(:transaction_groups) do
      remove :description
    end
  end

  def down do
    alter table(:transaction_groups) do
      add :description, :text
    end

    create table(:classifier_corrections) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :group_id, references(:transaction_groups, on_delete: :delete_all), null: false
      add :text, :text, null: false
      add :source, :string, default: "manual"

      timestamps()
    end

    create index(:classifier_corrections, [:group_id])
    create unique_index(:classifier_corrections, [:user_id, :text])
  end
end
