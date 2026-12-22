defmodule FinanceWeb.MCP.Tools.ComparePeriods do
  @moduledoc """
  Compares two date ranges: income and expenses totals of each, and the
  expenses per category with the difference (b minus a), largest change
  first. One currency (default EUR), never converted.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "compare_periods",
    annotations: %{readOnlyHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from_a, :string, required: true, description: "First day of period a, YYYY-MM-DD")
    field(:to_a, :string, required: true, description: "Last day of period a, YYYY-MM-DD")
    field(:from_b, :string, required: true, description: "First day of period b, YYYY-MM-DD")
    field(:to_b, :string, required: true, description: "Last day of period b, YYYY-MM-DD")
    field(:currency, :string, description: "ISO currency code (default EUR)")
  end

  @impl true
  def execute(params, frame) do
    scope = Helpers.scope(frame)
    opts = [currency: params[:currency] || "EUR"]

    with {:ok, from_a} <- Helpers.required_date(params[:from_a], "from_a"),
         {:ok, to_a} <- Helpers.required_date(params[:to_a], "to_a"),
         {:ok, from_b} <- Helpers.required_date(params[:from_b], "from_b"),
         {:ok, to_b} <- Helpers.required_date(params[:to_b], "to_b"),
         :ok <- Helpers.check_range(from_a, to_a),
         :ok <- Helpers.check_range(from_b, to_b) do
      a = by_category(scope, from_a, to_a, opts)
      b = by_category(scope, from_b, to_b, opts)

      %{
        currency: opts[:currency],
        period_a: totals(scope, from_a, to_a, opts),
        period_b: totals(scope, from_b, to_b, opts),
        expenses_by_category: categories(a, b)
      }
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end

  defp totals(scope, from, to, opts) do
    %{
      from: from,
      to: to,
      income_total: Transactions.income_total(scope, from, to, opts),
      expenses_total: Transactions.expenses_total(scope, from, to, opts)
    }
  end

  defp by_category(scope, from, to, opts) do
    scope |> Transactions.expenses_by_group(from, to, opts) |> Map.new(&{&1.name, &1.total})
  end

  defp categories(a, b) do
    zero = Decimal.new(0)

    (Map.keys(a) ++ Map.keys(b))
    |> Enum.uniq()
    |> Enum.map(fn name ->
      total_a = Map.get(a, name, zero)
      total_b = Map.get(b, name, zero)
      %{category: name, a: total_a, b: total_b, delta: Decimal.sub(total_b, total_a)}
    end)
    |> Enum.sort_by(&Decimal.abs(&1.delta), {:desc, Decimal})
  end
end
