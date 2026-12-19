defmodule Finance.Repo.Migrations.AddNotesToTransactions do
  use Ecto.Migration

  @moduledoc """
  Adds a free-text `notes` field to transactions. Distinct from `purpose`
  which is the bank-provided "Verwendungszweck" — `notes` is user-owned and
  meant for context that the bank doesn't know ("Geschenk für Jonas", "war
  doppelt belastet — Reklamation läuft", etc.).
  """

  def change do
    alter table(:transactions) do
      add :notes, :text
    end
  end
end
