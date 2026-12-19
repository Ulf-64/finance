defmodule Finance.Repo.Migrations.AddLastConsentReminderAt do
  use Ecto.Migration

  def change do
    alter table(:bank_connections) do
      add :last_consent_reminder_at, :utc_datetime
    end
  end
end
