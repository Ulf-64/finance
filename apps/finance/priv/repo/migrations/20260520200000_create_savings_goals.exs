defmodule Finance.Repo.Migrations.CreateSavingsGoals do
  use Ecto.Migration

  @moduledoc """
  Standalone bucket tracker for savings goals like "Notgroschen 5.000 €" or
  "Urlaubskasse 1.500 €". Not linked to transactions — the user enters the
  current amount manually. Reason: any auto-linking (account balance, category
  sum, dedicated tx tags) requires assumptions that vary per user. Manual is
  the only honest v1.
  """

  def change do
    create table(:savings_goals) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :target_amount, :decimal, precision: 15, scale: 2, null: false
      add :current_amount, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :target_date, :date
      add :description, :text

      timestamps()
    end

    create unique_index(:savings_goals, [:name])
  end
end
