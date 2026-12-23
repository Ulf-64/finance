defmodule FinanceWeb.MCP.Tools.SimulateSale do
  @moduledoc """
  Simulates selling a position today and estimates the German capital gains
  tax it adds this year: the FIFO gain of the sale and this year's estimated
  tax without and with it (Sparer-Pauschbetrag, loss carry-forward and the
  year's other sales included). Nothing is stored. An estimate, not tax
  advice.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "simulate_sale",
    annotations: %{readOnlyHint: true}

  alias Finance.Depots
  alias Finance.Tax
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:isin, :string,
      required: true,
      description: "ISIN of the position; portfolio_summary lists them"
    )

    field(:quantity, {:either, {:integer, :float}},
      description: "Units to sell (default the whole position)"
    )

    field(:price, {:either, {:integer, :float}},
      description: "Sale price per unit in the position's currency (default the current price)"
    )

    field(:depot_id, :integer, description: "Depot, needed when several depots hold the ISIN")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)

    with {:ok, depot, holding} <- find_holding(scope, params[:isin], params[:depot_id]),
         quantity = Helpers.decimal(params[:quantity]) || holding.quantity,
         {:ok, sim} <-
           Tax.simulate_sale(scope, holding, quantity, Helpers.decimal(params[:price])) do
      %{
        depot: depot.name,
        name: holding.name,
        isin: holding.isin,
        quantity: quantity,
        price: sim.sale.trade.price,
        currency: holding.currency,
        proceeds_eur: sim.sale.proceeds_eur,
        cost_eur: sim.sale.cost_eur,
        gain_eur: sim.sale.gain_eur,
        cost_basis: cost_basis(sim.sale.status),
        tax_before: sim.tax_before,
        tax_after: sim.tax_after,
        extra_tax: sim.extra_tax
      }
      |> Helpers.reply(frame)
    else
      {:error, reason} -> Helpers.error(message(reason), frame)
    end
  end

  defp find_holding(scope, isin, depot_id) do
    matches =
      for depot <- Depots.list_depots(scope),
          is_nil(depot_id) or depot.id == depot_id,
          holding <- depot.holdings,
          holding.isin == isin,
          do: {depot, holding}

    case matches do
      [{depot, holding}] ->
        {:ok, depot, holding}

      [] ->
        {:error, "no position with ISIN #{isin}"}

      several ->
        depots = Enum.map_join(several, ", ", fn {d, _} -> "#{d.name} (depot_id #{d.id})" end)
        {:error, "several depots hold #{isin}: #{depots}; pass depot_id"}
    end
  end

  defp cost_basis(:exact), do: "exact from the recorded buys"
  defp cost_basis(:estimated), do: "estimated from the position's purchase price"
  defp cost_basis(:unknown), do: "unknown, gain and tax are not reliable"

  defp message(:invalid_quantity), do: "quantity must be greater than 0"
  defp message(:quantity_exceeds_position), do: "quantity exceeds the position"
  defp message(:no_price), do: "the position has no current price; pass price"
  defp message(:no_isin), do: "the position has no ISIN"
  defp message(message) when is_binary(message), do: message
end
