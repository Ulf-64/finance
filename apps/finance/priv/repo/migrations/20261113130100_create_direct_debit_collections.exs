defmodule Finance.Repo.Migrations.CreateDirectDebitCollections do
  use Ecto.Migration

  def change do
    create table(:direct_debit_collections) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :account_id, references(:accounts, on_delete: :nilify_all)
      add :mandate_id, references(:direct_debit_mandates, on_delete: :nilify_all)

      # Snapshot of the mandate at collection time. Pain.008 export and the
      # history stay correct when the mandate is edited or deleted later.
      add :creditor_id, :string, null: false
      add :mandate_reference, :string, null: false
      add :mandate_date, :date, null: false
      add :debtor_name, :string, null: false
      add :debtor_iban, :string, null: false
      add :debtor_bic, :string
      add :sequence_type, :string, null: false, default: "RCUR"
      add :local_instrument, :string, null: false, default: "CORE"

      add :amount, :decimal, precision: 15, scale: 2, null: false
      add :currency, :string, null: false, default: "EUR"
      add :remittance, :text
      add :end_to_end_id, :string
      add :collection_date, :date, null: false

      add :status, :string, null: false, default: "draft"
      add :exported_at, :utc_datetime

      timestamps()
    end

    create index(:direct_debit_collections, [:user_id, :status])
    create index(:direct_debit_collections, [:mandate_id])
  end
end
