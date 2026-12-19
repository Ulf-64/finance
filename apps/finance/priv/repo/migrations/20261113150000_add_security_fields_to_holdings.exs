defmodule Finance.Repo.Migrations.AddSecurityFieldsToHoldings do
  use Ecto.Migration

  def change do
    alter table(:holdings) do
      # WKN (Wertpapierkennnummer) and the trading venue. Comdirect already
      # delivers the WKN, it just had nowhere to go.
      add :wkn, :string
      add :market, :string

      # Face value of a bond. Shown and exported, but valuation stays
      # quantity × price (see Finance.Holding).
      add :nominal, :decimal, precision: 15, scale: 2

      # Purchase date, used for display and the profit view.
      add :purchase_date, :date
    end
  end
end
