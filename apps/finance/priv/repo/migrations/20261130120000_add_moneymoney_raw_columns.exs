defmodule Finance.Repo.Migrations.AddMoneyMoneyRawColumns do
  use Ecto.Migration

  @moduledoc """
  Keeps MoneyMoney fields that have no first-class app column.

  The MoneyMoney database import maps the fields the app uses and stores the
  rest as JSON in `raw`, instead of adding a column for every MoneyMoney
  field. This mirrors `transactions.raw` and keeps the core schema stable.
  """

  def change do
    alter table(:accounts) do
      add :raw, :map
    end

    alter table(:account_groups) do
      add :raw, :map
    end

    alter table(:depots) do
      add :raw, :map
    end

    alter table(:holdings) do
      add :raw, :map
    end

    alter table(:transaction_groups) do
      add :raw, :map
    end

    alter table(:category_groups) do
      add :raw, :map
    end

    alter table(:recipients) do
      add :raw, :map
    end
  end
end
