defmodule FinanceWeb.MCP.Tools.PortfolioPerformance do
  @moduledoc """
  Answers "how did my depot do compared with the S&P 500 (or another index)?".
  Returns the depot's return over the period next to the benchmark's, both in
  EUR, with month-end values and the return per position. Buys and sells in
  the period are cash flows, not gains (Modified Dietz). Dividends paid out
  to the cash account are not included, and neither are positions sold
  completely before today; `missing` lists positions without price history.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "portfolio_performance",
    annotations: %{readOnlyHint: true}

  alias Finance.Depots
  alias FinanceWeb.MCP.Helpers

  @default_benchmark "^GSPC"

  schema do
    field(:from, :string, description: "Start, YYYY-MM-DD (default January 1 of this year)")
    field(:to, :string, description: "End, YYYY-MM-DD (default today)")

    field(:benchmark, :string,
      description:
        "Yahoo Finance symbol of the benchmark (default ^GSPC, the S&P 500). " <>
          "Others: ^NDX Nasdaq 100, ^GDAXI DAX, ^STOXX50E Euro Stoxx 50, URTH MSCI World ETF"
    )
  end

  @impl true
  def execute(params, frame) do
    today = Date.utc_today()
    benchmark = params[:benchmark] || @default_benchmark

    with {:ok, from} <- Helpers.date(params[:from], Date.new!(today.year, 1, 1)),
         {:ok, to} <- Helpers.date(params[:to], today),
         :ok <- Helpers.check_range(from, to),
         {:ok, report} <- Depots.performance(Helpers.scope(frame), from, to, benchmark) do
      report
      |> Map.put(:difference_pct, difference(report))
      |> Helpers.reply(frame)
    else
      {:error, reason} -> Helpers.error(message(reason, benchmark), frame)
    end
  end

  defp difference(%{portfolio: %{return_pct: p}, benchmark: %{return_pct: b}})
       when not is_nil(p) and not is_nil(b),
       do: Decimal.sub(p, b)

  defp difference(_report), do: nil

  defp message({:benchmark, _reason}, benchmark),
    do: "no price history for benchmark #{benchmark} in this period"

  defp message(:no_prices, _benchmark), do: "no price history found for any position"
  defp message(:empty_period, _benchmark), do: "no trading day with prices in this period"
  defp message(message, _benchmark) when is_binary(message), do: message
end
