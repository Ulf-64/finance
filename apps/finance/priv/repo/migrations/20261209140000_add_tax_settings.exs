defmodule Finance.Repo.Migrations.AddTaxSettings do
  use Ecto.Migration

  @moduledoc """
  Settings the capital gains tax estimate needs: joint assessment and church
  tax per user, and the Freistellungsauftrag per depot (bank).
  """

  def change do
    alter table(:user_settings) do
      add :tax_joint, :boolean, null: false, default: false
      # "none", "8" or "9" (percent of the income tax)
      add :church_tax, :string, null: false, default: "none"
    end

    alter table(:depots) do
      # Freistellungsauftrag given to the depot's bank, in EUR; NULL = none.
      add :exemption_order_eur, :decimal
    end
  end
end
