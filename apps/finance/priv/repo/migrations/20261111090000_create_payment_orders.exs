defmodule Finance.Repo.Migrations.CreatePaymentOrders do
  use Ecto.Migration

  def change do
    create table(:payment_orders) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :bank_connection_id, references(:bank_connections, on_delete: :nilify_all)
      add :account_id, references(:accounts, on_delete: :nilify_all)

      add :provider, :string, null: false
      add :provider_payment_id, :string
      add :aspsp_name, :string
      add :aspsp_country, :string, size: 2
      add :state, :string, null: false

      add :payment_type, :string, null: false, default: "SEPA"
      add :debtor_iban, :string
      add :creditor_name, :string, null: false
      add :creditor_iban, :string, null: false
      add :creditor_bic, :string
      add :amount, :decimal, precision: 15, scale: 2, null: false
      add :currency, :string, null: false, default: "EUR"
      add :remittance, :text
      add :end_to_end_id, :string
      add :requested_execution_date, :date

      add :status, :string, null: false, default: "created"
      add :status_reason, :text
      add :authorization_url, :text
      add :final_status, :boolean, null: false, default: false
      add :raw, :map

      timestamps()
    end

    create index(:payment_orders, [:user_id])
    create index(:payment_orders, [:provider_payment_id])
    create unique_index(:payment_orders, [:state])
  end
end
