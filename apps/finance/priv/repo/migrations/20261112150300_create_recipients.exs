defmodule Finance.Repo.Migrations.CreateRecipients do
  use Ecto.Migration

  def change do
    create table(:recipients) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :iban, :string, null: false
      add :bic, :string

      timestamps()
    end

    create unique_index(:recipients, [:user_id, :iban])
    create index(:recipients, [:user_id, :name])

    # Existing payments already contain the recipient book of the past.
    execute(
      """
      INSERT INTO recipients (user_id, name, iban, bic, inserted_at, updated_at)
      SELECT user_id, MAX(creditor_name), creditor_iban, MAX(creditor_bic),
             CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM payment_orders
      WHERE creditor_iban IS NOT NULL AND creditor_iban != ''
      GROUP BY user_id, creditor_iban
      """,
      "DELETE FROM recipients"
    )
  end
end
