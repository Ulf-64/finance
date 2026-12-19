defmodule Finance.Repo.Migrations.AddTargetAccountToPaymentOrders do
  use Ecto.Migration

  def change do
    alter table(:payment_orders) do
      add :target_account_id, references(:accounts, on_delete: :nilify_all)
    end

    create index(:payment_orders, [:target_account_id])
  end
end
