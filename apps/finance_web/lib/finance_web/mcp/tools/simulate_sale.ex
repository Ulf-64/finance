defmodule FinanceWeb.MCP.Tools.SimulateSale do
  @moduledoc """
  Answers "how much tax do I pay if I sell X?" from the user's own depots.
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
    field(:security, :string,
      required: true,
      description: "The position to sell: ISIN, WKN, ticker symbol or part of its name"
    )

    field(:quantity, {:either, {:integer, :float}},
      description: "Units to sell (default the whole position)"
    )

    field(:price, {:either, {:integer, :float}},
      description: "Sale price per unit in the position's currency (default the current price)"
    )

    field(:fees, {:either, {:integer, :float}},
      description:
        "Fees of the sale in the position's currency (default those of the depot's latest sale, else 0)"
    )

    field(:depot_id, :integer, description: "Depot, needed when several depots hold the security")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)

    with {:ok, depot, holding} <- find_holding(scope, params[:security], params[:depot_id]),
         quantity = Helpers.decimal(params[:quantity]) || holding.quantity,
         {:ok, sim} <-
           Tax.simulate_sale(
             scope,
             holding,
             quantity,
             Helpers.decimal(params[:price]),
             Helpers.decimal(params[:fees])
           ) do
      %{
        depot: depot.name,
        name: holding.name,
        isin: holding.isin,
        quantity: quantity,
        price: sim.sale.trade.price,
        currency: holding.currency,
        fees: sim.fees,
        fees_source: sim.fees_source,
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

  defp find_holding(scope, security, depot_id) do
    positions =
      for depot <- Depots.list_depots(scope),
          is_nil(depot_id) or depot.id == depot_id,
          holding <- depot.holdings,
          do: {depot, holding}

    case matches(positions, String.trim(security)) do
      [{depot, holding}] ->
        {:ok, depot, holding}

      [] ->
        {:error, "no position matches #{inspect(security)}"}

      several ->
        listed =
          Enum.map_join(several, "; ", fn {d, h} ->
            "#{h.name} (ISIN #{h.isin}) in #{d.name} (depot_id #{d.id})"
          end)

        {:error,
         "several positions match #{inspect(security)}: #{listed}; " <>
           "pass the ISIN, and depot_id if several depots hold it"}
    end
  end

  # An exact ISIN, WKN or symbol wins over a match on part of the name.
  defp matches(positions, security) do
    key = String.upcase(security)

    case Enum.filter(positions, fn {_d, h} -> key in codes(h) end) do
      [] -> Enum.filter(positions, fn {_d, h} -> String.contains?(upcase(h.name), key) end)
      exact -> exact
    end
  end

  defp codes(holding), do: Enum.map([holding.isin, holding.wkn, holding.symbol], &upcase/1)

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)

  defp cost_basis(:exact), do: "exact from the recorded buys"
  defp cost_basis(:estimated), do: "estimated from the position's purchase price"
  defp cost_basis(:unknown), do: "unknown, gain and tax are not reliable"

  defp message(:invalid_quantity), do: "quantity must be greater than 0"
  defp message(:quantity_exceeds_position), do: "quantity exceeds the position"
  defp message(:no_price), do: "the position has no current price; pass price"
  defp message(:invalid_fees), do: "fees must not be negative"
  defp message(:no_isin), do: "the position has no ISIN"
  defp message(message) when is_binary(message), do: message
end
