defmodule FinanceWeb.MCP.Tools.AccountBalanceHistory do
  @moduledoc """
  Balance history of the accounts over a date range: opening and closing
  balance, change, income and expenses per account, and the balance at the
  end of each month. Each account stays in its own currency.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "account_balance_history",
    annotations: %{readOnlyHint: true}

  alias Finance.Reports
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:from, :string, required: true, description: "First day, YYYY-MM-DD")
    field(:to, :string, required: true, description: "Last day, YYYY-MM-DD")
    field(:account_id, :integer, description: "Only this account (id from list_accounts)")
  end

  @impl true
  def execute(params, frame) do
    with {:ok, from} <- Helpers.required_date(params[:from], "from"),
         {:ok, to} <- Helpers.required_date(params[:to], "to"),
         :ok <- Helpers.check_range(from, to) do
      frame
      |> Helpers.scope()
      |> Reports.account_balances(from, to)
      |> Map.fetch!(:rows)
      |> Enum.filter(&(is_nil(params[:account_id]) or &1.account.id == params[:account_id]))
      |> Enum.map(&row/1)
      |> then(&%{from: from, to: to, accounts: &1})
      |> Helpers.reply(frame)
    else
      {:error, message} -> Helpers.error(message, frame)
    end
  end

  defp row(row) do
    %{
      account_id: row.account.id,
      account: row.account.name,
      currency: row.account.currency || "EUR",
      opening: row.opening,
      closing: row.closing,
      change: row.change,
      income: row.income,
      expenses: row.expenses,
      month_end: month_end(row.points)
    }
  end

  # The daily series is too long for a model; the last point of each month
  # carries the shape.
  defp month_end(points) do
    points
    |> Enum.group_by(fn {date, _balance} -> {date.year, date.month} end)
    |> Enum.map(fn {_month, month_points} ->
      {date, balance} = List.last(month_points)
      %{date: date, balance: balance}
    end)
    |> Enum.sort_by(& &1.date, Date)
  end
end
