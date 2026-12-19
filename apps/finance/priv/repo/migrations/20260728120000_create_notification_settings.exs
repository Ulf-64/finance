defmodule Finance.Repo.Migrations.CreateNotificationSettings do
  use Ecto.Migration

  def change do
    create table(:notification_settings) do
      add :budget_alerts, :boolean, default: true, null: false
      add :anomaly_alerts, :boolean, default: true, null: false
      add :subscription_alerts, :boolean, default: true, null: false
      add :liquidity_alerts, :boolean, default: true, null: false

      # Warn once the projected low point falls below this. 0 = "don't go
      # overdrawn"; a user with a Dispo can set a positive reserve.
      add :liquidity_threshold, :decimal, precision: 15, scale: 2, default: 0, null: false

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create unique_index(:notification_settings, [:user_id])

    # Dedup ledger. A row means "this exact alert already went out", which is
    # what makes the checks safe to run on every import: the same budget
    # breach in the same month resolves to the same key and stays quiet.
    create table(:sent_notifications) do
      add :key, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps(updated_at: false)
    end

    create unique_index(:sent_notifications, [:user_id, :key])
  end
end
