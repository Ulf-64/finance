defmodule Finance.Repo.Migrations.CreateClassifierCorrections do
  use Ecto.Migration

  @moduledoc """
  Persists manual user classifications so the embedding-based classifier
  can learn over time. Each row links a normalized booking-text to a
  `TransactionGroup`; the Bumblebee classifier aggregates these alongside
  the group's hand-curated `description` when computing label embeddings.

  Cascade: deleting the group drops its corrections (data without context).
  Unique index on `text`: one canonical assignment per normalized text —
  re-classifying the same text to a different group overwrites the
  previous correction (handled in `Finance.Transactions.set_group/2`).
  """

  def change do
    create table(:classifier_corrections) do
      add :user_id, references(:users, on_delete: :delete_all), null: false

      add :group_id,
          references(:transaction_groups, on_delete: :delete_all),
          null: false

      add :text, :text, null: false
      add :source, :string, default: "manual"

      timestamps()
    end

    create index(:classifier_corrections, [:group_id])
    create unique_index(:classifier_corrections, [:text])
  end
end
