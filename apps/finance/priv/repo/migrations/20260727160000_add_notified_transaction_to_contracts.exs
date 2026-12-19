defmodule Finance.Repo.Migrations.AddNotifiedTransactionToContracts do
  use Ecto.Migration

  def change do
    alter table(:contracts) do
      # The booking the last price alert was about. Re-analysis (e.g. "alle neu
      # prüfen") compares against this instead of notifying again, so the user
      # gets one message per new payment rather than one per analysis run.
      add :notified_transaction_id,
          references(:transactions, on_delete: :nilify_all)
    end
  end
end
