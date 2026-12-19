defmodule Finance.Repo.Migrations.AddBatchToPaymentOrders do
  use Ecto.Migration

  def change do
    alter table(:payment_orders) do
      # Drafts live in the outbox until the user sends them. Orders sent
      # together share a batch_id and one provider payment.
      add :batch_id, :string
      add :sent_at, :utc_datetime
    end

    create index(:payment_orders, [:batch_id])
  end
end
