defmodule FinanceWeb.MCP.Tools.TaxOverview do
  @moduledoc """
  The German capital gains tax estimate of a year from the depots: realised
  gains and losses, capital income, Sparer-Pauschbetrag used and left, the
  estimated tax and the Freistellungsauftrag per depot. An estimate, not tax
  advice.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "tax_overview",
    annotations: %{readOnlyHint: true}

  alias Finance.Tax
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:year, :integer, description: "Calendar year (default the current year)")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)
    year = params[:year] || Date.utc_today().year
    estimate = Tax.year_report(scope, year).estimate
    allowance = Tax.allowance_status(scope, year)

    %{
      year: year,
      income: estimate.income,
      shares: estimate.share,
      other: estimate.other,
      allowance: allowance.allowance,
      allowance_used: allowance.used,
      allowance_left: allowance.left,
      taxable: estimate.taxable,
      tax: estimate.tax,
      withheld: estimate.withheld,
      carry_forward: estimate.carry_forward,
      sales_without_cost_basis: estimate.unknown_sales,
      depots:
        Enum.map(allowance.depots, fn row ->
          %{
            depot: row.depot.name,
            income: row.income,
            exemption_order: row.exemption_order,
            over_exemption_order: row.over?
          }
        end)
    }
    |> Helpers.reply(frame)
  end
end
