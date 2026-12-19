defmodule Finance.Repo.Migrations.CreateUsersAuthTables do
  use Ecto.Migration

  # Runs before every content table so those can reference :users directly.
  #
  # Email was `citext` under PostgreSQL. SQLite has no such type; the column
  # carries `COLLATE NOCASE` instead, which makes both the equality lookup and
  # the unique index case-insensitive — the same guarantee, one collation.
  def change do
    create table(:users) do
      add :email, :string, null: false, collation: :nocase
      add :hashed_password, :string
      add :confirmed_at, :naive_datetime

      timestamps()
    end

    create unique_index(:users, [:email])

    create table(:users_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token, :binary, null: false
      add :context, :string, null: false
      add :sent_to, :string
      add :authenticated_at, :naive_datetime

      timestamps(updated_at: false)
    end

    create index(:users_tokens, [:user_id])
    create unique_index(:users_tokens, [:context, :token])
  end
end
