defmodule FinanceWeb.MCP.Tools.LiquidityForecast do
  @moduledoc """
  Projects the cash balance of all open accounts forward from today, from
  contracts, subscriptions, standing orders and the usual variable spend:
  opening and closing balance, the lowest point and the expected bookings.
  One currency (default EUR), never converted.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "liquidity_forecast",
    annotations: %{readOnlyHint: true}

  alias Finance.Liquidity
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:horizon_days, :integer, description: "Days to project (default 30, at most 365)")
    field(:currency, :string, description: "ISO currency code (default EUR)")
  end

  @impl true
  def execute(params, frame) do
    horizon = (params[:horizon_days] || Liquidity.default_horizon_days()) |> max(1) |> min(365)
    currency = params[:currency] || "EUR"

    forecast =
      Liquidity.forecast(Helpers.scope(frame), horizon_days: horizon, currency: currency)

    %{
      currency: currency,
      start_date: forecast.start_date,
      end_date: forecast.end_date,
      opening_balance: forecast.opening_balance,
      closing_balance: forecast.closing_balance,
      low_point: forecast.low_point,
      total_income: forecast.total_income,
      total_expenses: forecast.total_expenses,
      events: Enum.map(forecast.events, &event/1),
      note: Helpers.untrusted_note()
    }
    |> Helpers.reply(frame)
  end

  defp event(e) do
    %{
      date: e.date,
      label: e.label,
      amount: e.amount,
      cadence: e.cadence,
      source: e.source,
      overdue: e.overdue,
      balance_after: e.balance_after
    }
  end
end
