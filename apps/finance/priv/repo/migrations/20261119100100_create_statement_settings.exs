defmodule Finance.Repo.Migrations.CreateStatementSettings do
  use Ecto.Migration

  @moduledoc """
  Per-account statement retrieval settings (SPECIFICATION.md §8.6.1.3):
  enable/disable, automatic retrieval, interval, fixed day, protocol and the
  bookkeeping for the next/previous run.
  """

  def change do
    create table(:statement_settings) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false

      add :enabled, :boolean, null: false, default: false
      add :automatic, :boolean, null: false, default: true
      add :interval_months, :integer, null: false, default: 1
      add :day_of_month, :integer, null: false, default: 1
      add :protocol, :string, null: false, default: "fints"

      add :next_run_on, :date
      add :last_run_at, :utc_datetime
      add :last_status, :string
      add :last_error, :string
      add :last_log, :text
      add :last_new_count, :integer, null: false, default: 0
      add :retry_daily, :boolean, null: false, default: false

      timestamps()
    end

    create unique_index(:statement_settings, [:account_id])
    create index(:statement_settings, [:user_id, :next_run_on])
  end
end
