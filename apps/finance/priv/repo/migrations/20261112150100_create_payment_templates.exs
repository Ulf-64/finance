defmodule Finance.Repo.Migrations.CreatePaymentTemplates do
  use Ecto.Migration

  def change do
    create table(:payment_template_groups) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps()
    end

    create unique_index(:payment_template_groups, [:user_id, :name])

    create table(:payment_templates) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :group_id, references(:payment_template_groups, on_delete: :nilify_all)

      add :name, :string, null: false
      add :payment_type, :string, null: false, default: "SEPA"
      add :creditor_name, :string, null: false
      add :creditor_iban, :string, null: false
      add :creditor_bic, :string
      add :amount, :decimal, precision: 15, scale: 2
      add :currency, :string, null: false, default: "EUR"
      add :remittance, :text
      add :end_to_end_id, :string

      timestamps()
    end

    create index(:payment_templates, [:user_id])
    create index(:payment_templates, [:group_id])
  end
end
