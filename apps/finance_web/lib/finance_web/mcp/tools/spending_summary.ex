defmodule FinanceWeb.MCP.Tools.SpendingSummary do
  @moduledoc """
  Summarizes income and expenses for a date range: totals, expenses per
  category and the monthly cashflow. Amounts are in one currency (default
  EUR) and never converted.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "spending_summary",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, required: true, description: "First booking date, YYYY-MM-DD")
    field(:to, :string, required: true, description: "Last booking date, YYYY-MM-DD")
    field(:currency, :string, description: "ISO currency code (default EUR)")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)
    opts = [currency: params[:currency] || "EUR"]

    with {:ok, from} <- Helpers.date(params[:from], nil),
         {:ok, to} <- Helpers.date(params[:to], nil),
         :ok <- check_range(from, to) do
      months = (to.year - from.year) * 12 + to.month - from.month + 1

      %{
        currency: opts[:currency],
        income_total: Transactions.income_total(scope, from, to, opts),
        expenses_total: Transactions.expenses_total(scope, from, to, opts),
        expenses_by_category:
          scope
          |> Transactions.expenses_by_group(from, to, opts)
          |> Enum.map(&%{category: &1.name, total: &1.total}),
        monthly_cashflow:
          scope
          |> Transactions.cashflow_by_month(to, months, opts)
          |> Enum.map(&Map.take(&1, [:month, :income, :expenses, :net]))
      }
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end

  defp check_range(from, to) do
    if Date.compare(from, to) == :gt, do: {:error, "from must not be after to"}, else: :ok
  end
end
