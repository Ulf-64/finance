defmodule Finance.Repo.Migrations.AddDescriptionToTransactionGroups do
  use Ecto.Migration

  def change do
    alter table(:transaction_groups) do
      add :description, :text
    end
  end
end
