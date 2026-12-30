defmodule Finance.Repo.Migrations.AddNoticeTermsToContracts do
  use Ecto.Migration

  def change do
    alter table(:contracts) do
      add :ends_on, :date
      add :notice_months, :integer
      add :notice_basis, :string
      add :renewal_months, :integer
    end

    alter table(:notification_settings) do
      add :contract_deadline_alerts, :boolean, default: true, null: false
      add :contract_reminder_days, :integer, default: 30, null: false
    end
  end
end
