defmodule Finance.Repo.Migrations.CreateDirectDebitMandates do
  use Ecto.Migration

  def change do
    create table(:direct_debit_mandates) do
      add :user_id, references(:users, on_delete: :delete_all), null: false

      # The user acts as creditor and collects money from the debtor.
      add :creditor_id, :string, null: false
      add :mandate_reference, :string, null: false
      add :debtor_name, :string, null: false
      add :debtor_iban, :string, null: false
      add :debtor_bic, :string
      add :mandate_date, :date, null: false

      # SEPA sequence (FRST/RCUR/FNAL/OOFF) and scheme (CORE/B2B).
      add :sequence_type, :string, null: false, default: "RCUR"
      add :local_instrument, :string, null: false, default: "CORE"
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    # A mandate is identified by its creditor and mandate reference. The name
    # follows the SQLite adapter's `table_columns_index` convention, which is
    # what the adapter reports for a violated unique index.
    create unique_index(:direct_debit_mandates, [:user_id, :creditor_id, :mandate_reference])
  end
end
