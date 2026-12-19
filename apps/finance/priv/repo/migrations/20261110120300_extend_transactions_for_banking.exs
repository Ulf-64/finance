defmodule Finance.Repo.Migrations.ExtendTransactionsForBanking do
  use Ecto.Migration

  def change do
    alter table(:transactions) do
      add :external_id, :string
      add :currency, :string
      add :end_to_end_reference, :string
      add :purpose_code, :string
      add :original_amount, :decimal, precision: 15, scale: 2
      add :original_currency, :string
      add :exchange_rate, :decimal, precision: 15, scale: 8
      add :raw, :map
    end

    create unique_index(:transactions, [:account_id, :external_id],
             where: "external_id IS NOT NULL",
             name: :transactions_account_external_index
           )
  end
end
