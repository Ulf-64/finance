defmodule Finance.Repo.Migrations.AddCheckedToTransactions do
  use Ecto.Migration

  # The MoneyMoney "checkmark": the user has reviewed a booking. Existing and
  # newly imported bookings start unchecked.
  def change do
    alter table(:transactions) do
      add :checked, :boolean, null: false, default: false
    end
  end
end
