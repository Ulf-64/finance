defmodule Finance.Repo.Migrations.AddTaxItemToTransactionGroups do
  use Ecto.Migration

  def change do
    # The tax item a category's bookings count towards (see
    # Finance.Tax.Deductions), e.g. "donations"; nil means none.
    alter table(:transaction_groups) do
      add :tax_item, :string
    end
  end
end
