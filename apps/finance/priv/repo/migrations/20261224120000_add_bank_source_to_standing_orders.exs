defmodule Finance.Repo.Migrations.AddBankSourceToStandingOrders do
  use Ecto.Migration

  def change do
    alter table(:standing_orders) do
      # "local" orders produce outbox drafts; "bank" orders are read from the
      # bank via FinTS (HKCDB), executed by the bank and only shown here.
      add :source, :string, null: false, default: "local"
      # Bank order id (or a content key) to match orders across syncs.
      add :external_id, :string
    end

    create unique_index(:standing_orders, [:account_id, :external_id])
  end
end
