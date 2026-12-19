defmodule Finance.Transactions.AnomalyDetector do
  @moduledoc """
  Detects categories whose spending in the most recent **complete** month
  deviates significantly from the 3 calendar months before it.

  Why the last complete month and not the current one? The current month is
  in-progress — early-month spend is naturally low, so an alert based on
  partial data either fires constantly (pro-rated) or never (raw). The last
  complete month gives one clean retrospective signal per category-month.

  Detection is pure: pass in a list of `category_history` entries (each
  carrying a group, three baseline spend values, and a comparison value) and
  the comparison month, get back a sorted list of anomalies.

  Sort order: severity desc, then delta_pct desc. Most-alarming surfaces first.
  """

  @medium_threshold_pct 30.0
  @high_threshold_pct 50.0

  @type severity :: :high | :medium

  @type category_history :: %{
          group: map(),
          baseline_spends: [Decimal.t()],
          comparison_spend: Decimal.t()
        }

  @type anomaly :: %{
          group: map(),
          comparison_month: Date.t(),
          comparison_spend: Decimal.t(),
          baseline_avg: Decimal.t(),
          delta_pct: float(),
          severity: severity()
        }

  @spec detect([category_history()], Date.t()) :: [anomaly()]
  def detect(histories, %Date{} = comparison_month) when is_list(histories) do
    histories
    |> Enum.flat_map(&detect_one(&1, comparison_month))
    |> Enum.sort_by(&{severity_rank(&1.severity), -&1.delta_pct})
  end

  # Drop entries with too-thin baselines — 3 monthly samples is the minimum
  # at which a "30% over average" claim is meaningful at all.
  defp detect_one(%{baseline_spends: spends}, _) when length(spends) < 3, do: []

  defp detect_one(
         %{group: group, baseline_spends: baseline_spends, comparison_spend: comparison_spend},
         comparison_month
       ) do
    avg = average(baseline_spends)

    cond do
      # Zero baseline — no statistical comparison possible without inviting
      # spurious "infinite %" alerts on first-time spend in a category.
      Decimal.equal?(avg, 0) ->
        []

      # No spend in the comparison month → can't be "over budget".
      Decimal.equal?(comparison_spend, 0) ->
        []

      true ->
        delta = delta_pct(comparison_spend, avg)

        case severity(delta) do
          nil ->
            []

          sev ->
            [
              %{
                group: group,
                comparison_month: comparison_month,
                comparison_spend: comparison_spend,
                baseline_avg: Decimal.round(avg, 2),
                delta_pct: delta,
                severity: sev
              }
            ]
        end
    end
  end

  defp average(decimals) do
    sum = Enum.reduce(decimals, Decimal.new(0), &Decimal.add/2)
    Decimal.div(sum, Decimal.new(length(decimals)))
  end

  defp delta_pct(current, avg) do
    current
    |> Decimal.sub(avg)
    |> Decimal.div(avg)
    |> Decimal.mult(100)
    |> Decimal.to_float()
  end

  defp severity(delta_pct) when delta_pct >= @high_threshold_pct, do: :high
  defp severity(delta_pct) when delta_pct >= @medium_threshold_pct, do: :medium
  defp severity(_), do: nil

  defp severity_rank(:high), do: 0
  defp severity_rank(:medium), do: 1
end
