defmodule FinanceWeb.MCP.Tools.PortfolioSummary do
  @moduledoc """
  The user's depots with their positions: quantity, price, value in EUR and
  profit since purchase, plus the total and the allocation by asset class.
  With `from` (and optionally `to`) it adds the value history of the period
  as month-end totals.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "portfolio_summary",
    annotations: %{readOnlyHint: true}

  alias Finance.Depots
  alias Finance.Holding
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, description: "Start of the value history, YYYY-MM-DD (optional)")
    field(:to, :string, description: "End of the value history, YYYY-MM-DD (default today)")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)

    with {:ok, from} <- Helpers.date(params[:from], nil),
         {:ok, to} <- Helpers.date(params[:to], Date.utc_today()),
         :ok <- if(from, do: Helpers.check_range(from, to), else: :ok) do
      %{
        total_eur: Depots.portfolio_total(scope),
        depots: scope |> Depots.list_depots() |> Enum.map(&depot/1),
        allocation: Depots.allocation(scope),
        unconverted_currencies: Depots.fx_status(scope).unconverted
      }
      |> put_history(scope, from, to)
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end

  defp depot(depot) do
    %{
      id: depot.id,
      name: depot.name,
      bank: depot.bank,
      total_eur: depot.total,
      holdings: Enum.map(depot.holdings, &holding/1)
    }
  end

  defp holding(h) do
    %{
      name: h.name,
      isin: h.isin,
      wkn: h.wkn,
      type: h.type,
      quantity: h.quantity,
      currency: h.currency,
      current_price: h.current_price,
      price_updated_at: h.price_updated_at && DateTime.to_iso8601(h.price_updated_at),
      value_eur: Holding.current_value_eur(h),
      purchase_price: h.purchase_price,
      profit: Holding.profit(h),
      profit_pct: Holding.profit_pct(h)
    }
  end

  defp put_history(data, _scope, nil, _to), do: data

  defp put_history(data, scope, from, to) do
    history = Depots.portfolio_history(scope, from, to)

    month_end =
      history.series
      |> Enum.filter(&(&1["depot"] == "Gesamt"))
      |> Enum.group_by(&String.slice(&1["date"], 0, 7))
      |> Enum.map(fn {_month, rows} ->
        last = List.last(rows)
        %{date: last["date"], value_eur: last["value"]}
      end)
      |> Enum.sort_by(& &1.date)

    Map.put(data, :history, %{
      first_total: history.first_total,
      latest_total: history.latest_total,
      change: history.change,
      change_pct: history.change_pct,
      month_end: month_end
    })
  end
end
