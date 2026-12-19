defmodule Finance.Repo.Migrations.CreateUserSettings do
  use Ecto.Migration

  def change do
    create table(:user_settings) do
      # Scheduled PSD2 refreshes. Manual "sync now" stays available.
      add :auto_refresh_accounts, :boolean, default: true, null: false

      # Session lock (see FinanceWeb.UserAuth and the SessionLock hook).
      add :lock_on_inactivity, :boolean, default: true, null: false
      add :lock_after_minutes, :integer, default: 15, null: false
      add :lock_on_hidden, :boolean, default: true, null: false

      # Payments: whether the outbox is the default action, and whether a
      # template double click opens the confirmation instead of the editor.
      add :save_in_outbox, :boolean, default: true, null: false
      add :send_with_double_click, :boolean, default: false, null: false

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create unique_index(:user_settings, [:user_id])
  end
end
