defmodule Finance.Repo.Migrations.CreateFundClasses do
  use Ecto.Migration

  @moduledoc """
  The user's fund class per security (ISIN), which sets the Teilfreistellung
  of the tax estimate.

  Kept per ISIN rather than on holdings: holdings are replaced on every sync
  and disappear once a position is sold, the class must survive both.
  """

  def change do
    create table(:fund_classes) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :isin, :string, null: false
      add :fund_class, :string, null: false

      timestamps()
    end

    create unique_index(:fund_classes, [:user_id, :isin])
  end
end
