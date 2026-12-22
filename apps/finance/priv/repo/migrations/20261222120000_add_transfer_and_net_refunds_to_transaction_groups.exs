defmodule Finance.Repo.Migrations.AddTransferAndNetRefundsToTransactionGroups do
  use Ecto.Migration

  # `transfer`: bookings of the category are neither income nor expenses
  # (own accounts, crypto). `net_refunds`: positive bookings of the category
  # lower its expenses instead of counting as income.
  def change do
    alter table(:transaction_groups) do
      add :transfer, :boolean, default: false, null: false
      add :net_refunds, :boolean, default: false, null: false
    end
  end
end
