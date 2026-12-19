defmodule Finance.Repo.Migrations.CreateDismissedSubscriptions do
  use Ecto.Migration

  @moduledoc """
  Persists user choices to dismiss erkannte Subscriptions — false positives
  the detector keeps surfacing that the user explicitly wants to ignore.
  Keyed by `counterparty` (the same string the detector groups by) so the
  match is stable as long as the bank-provided payee/payer field doesn't
  change.
  """

  def change do
    create table(:dismissed_subscriptions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :counterparty, :string, null: false
      add :reason, :text

      timestamps()
    end

    create unique_index(:dismissed_subscriptions, [:counterparty])
  end
end
