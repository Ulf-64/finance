defmodule FinanceWeb.MCP.Tools.ListSubscriptions do
  @moduledoc """
  Lists recurring payments and incomes detected in the last 18 months,
  sorted by monthly impact. `status` is active or cancelled, `price_anomaly`
  is set when the latest amount deviates from the usual one.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "list_subscriptions",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:currency, :string, description: "ISO currency code (default EUR)")
  end

  @impl true
  def execute(params, frame) do
    frame
    |> Helpers.scope()
    |> Transactions.detect_subscriptions(currency: params[:currency] || "EUR")
    |> Enum.map(
      &Map.take(&1, [
        :counterparty,
        :iban,
        :cadence,
        :direction,
        :status,
        :median_amount,
        :monthly_equivalent,
        :occurrences,
        :last_seen,
        :next_expected,
        :price_anomaly
      ])
    )
    |> Helpers.reply(frame)
  end
end
