defmodule FinanceWeb.MCP.Tools.TopCounterparties do
  @moduledoc """
  The counterparties with the highest expenses in a date range, with total
  and number of bookings. One currency (default EUR), never converted.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "top_counterparties",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, required: true, description: "First booking date, YYYY-MM-DD")
    field(:to, :string, required: true, description: "Last booking date, YYYY-MM-DD")
    field(:limit, :integer, description: "Maximum rows (default 10, at most 200)")
    field(:currency, :string, description: "ISO currency code (default EUR)")
  end

  @impl true
  def execute(params, frame) do
    currency = params[:currency] || "EUR"

    with {:ok, from} <- Helpers.required_date(params[:from], "from"),
         {:ok, to} <- Helpers.required_date(params[:to], "to"),
         :ok <- Helpers.check_range(from, to) do
      frame
      |> Helpers.scope()
      |> Transactions.top_counterparties(from, to,
        limit: Helpers.limit(params[:limit], 10),
        currency: currency
      )
      |> then(&%{currency: currency, counterparties: &1, note: Helpers.untrusted_note()})
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end
end
