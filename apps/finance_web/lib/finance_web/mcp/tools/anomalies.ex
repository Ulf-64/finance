defmodule FinanceWeb.MCP.Tools.Anomalies do
  @moduledoc """
  Unusual spending: categories whose spend in the last complete month is far
  above their usual level, and single bookings far above what the same
  counterparty usually charges.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "anomalies",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    scope = Helpers.scope(frame)

    %{
      categories:
        scope
        |> Transactions.detect_anomalies()
        |> Enum.map(fn a ->
          %{
            category: a.group.name,
            month: a.comparison_month,
            spend: a.comparison_spend,
            usual_spend: a.baseline_avg,
            delta_pct: a.delta_pct,
            severity: a.severity
          }
        end),
      bookings:
        scope
        |> Transactions.detect_booking_anomalies()
        |> Enum.map(fn a ->
          %{
            transaction_id: Map.get(a.transaction, :id),
            booking_date: Map.get(a.transaction, :booking_date),
            counterparty: a.counterparty,
            amount: a.amount,
            currency: Map.get(a.transaction, :currency) || "EUR",
            usual_amount: a.median_amount,
            delta_pct: a.delta_pct,
            severity: a.severity
          }
        end),
      note: Helpers.untrusted_note()
    }
    |> Helpers.reply(frame)
  end
end
