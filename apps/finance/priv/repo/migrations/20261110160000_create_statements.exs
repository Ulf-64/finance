defmodule Finance.Repo.Migrations.CreateStatements do
  use Ecto.Migration

  def change do
    create table(:statements) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :nilify_all)
      add :name, :string, null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false, default: "application/pdf"
      add :byte_size, :integer, null: false
      add :digest, :string, null: false
      add :data, :binary, null: false
      add :statement_date, :date

      timestamps()
    end

    create index(:statements, [:user_id, :statement_date])
    create index(:statements, [:account_id])
    create unique_index(:statements, [:user_id, :digest])
  end
end
