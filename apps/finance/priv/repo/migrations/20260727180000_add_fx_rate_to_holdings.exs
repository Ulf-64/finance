defmodule Finance.Repo.Migrations.AddFxRateToHoldings do
  use Ecto.Migration

  def change do
    alter table(:holdings) do
      # Multiplier from the holding's own currency into EUR, captured alongside
      # the quote it belongs to. Stored rather than applied on the fly so a
      # total stays reproducible: you can see which rate produced it.
      #
      # Nullable on purpose — NULL means "not converted yet", which is a
      # different statement from "rate is 1". EUR holdings get an explicit 1.
      # 6 decimals covers the small-rate currencies (JPY→EUR ≈ 0.0061).
      add :fx_rate_eur, :decimal, precision: 15, scale: 6
    end
  end
end
