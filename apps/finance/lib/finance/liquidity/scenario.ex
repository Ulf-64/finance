defmodule Finance.Liquidity.Scenario do
  @moduledoc """
  What-if layer over `Finance.Liquidity.Forecast`.

  Takes the same items and opening balance as the regular forecast and adds
  the user's hypothetical changes to a second projection, so the two can be
  compared:

    * **one-off** — a single amount on a single date. Negative for a special
      repayment or a large purchase, positive for a bonus or a tax refund.
    * **monthly** — a permanent change on every remaining month, e.g. a
      salary increase or a higher savings rate (negative when the money
      leaves the tracked accounts).

  The comparison is deliberately limited to **liquid funds**. A special
  repayment lowers the balance here but also lowers the remaining debt by
  the same amount, so net wealth is unchanged — the forecast knows nothing
  about liabilities and must not pretend otherwise.

  Pure: no persistence, no database access. `parse/1` turns the form params
  into the adjustment map.
  """

  alias Finance.Liquidity.Forecast

  @type adjustments :: %{
          one_off_amount: Decimal.t() | nil,
          one_off_date: Date.t() | nil,
          monthly_amount: Decimal.t() | nil
        }

  @type t :: %{
          baseline: Forecast.t(),
          scenario: Forecast.t(),
          closing_delta: Decimal.t(),
          low_point_delta: Decimal.t(),
          one_off_ignored?: boolean()
        }

  @doc """
  Projects the scenario and the unchanged baseline side by side.

  The baseline is computed here rather than passed in, so both runs see the
  same items and horizon. `:one_off_ignored?` is true when a one-off is set
  but its date lies outside the window, so it can't show up in the result.
  """
  @spec compare([Forecast.item()], Decimal.t(), Date.t(), pos_integer(), adjustments()) :: t()
  def compare(
        items,
        %Decimal{} = opening_balance,
        %Date{} = start_date,
        horizon_days,
        adjustments
      ) do
    baseline = Forecast.project(items, opening_balance, start_date, horizon_days)
    one_off = one_off_item(adjustments, start_date)

    scenario =
      Forecast.project(
        items ++ one_off ++ monthly_item(adjustments, start_date),
        opening_balance,
        start_date,
        horizon_days
      )

    %{
      baseline: baseline,
      scenario: scenario,
      closing_delta: Decimal.sub(scenario.closing_balance, baseline.closing_balance),
      low_point_delta: Decimal.sub(scenario.low_point.balance, baseline.low_point.balance),
      one_off_ignored?: Enum.any?(one_off, &outside?(&1.next_due, scenario))
    }
  end

  defp outside?(date, forecast),
    do: Date.before?(date, forecast.start_date) or Date.after?(date, forecast.end_date)

  @doc "True when at least one adjustment is non-zero."
  @spec active?(adjustments()) :: boolean()
  def active?(adjustments) do
    nonzero?(Map.get(adjustments, :one_off_amount)) or
      nonzero?(Map.get(adjustments, :monthly_amount))
  end

  @doc """
  Reads the scenario form. Blank fields mean "no change"; German decimal
  commas are accepted. Unparsable values become `nil`, which drops them from
  the projection instead of raising.
  """
  @spec parse(map()) :: adjustments()
  def parse(params) when is_map(params) do
    %{
      one_off_amount: parse_amount(Map.get(params, "one_off_amount")),
      one_off_date: parse_date(Map.get(params, "one_off_date")),
      monthly_amount: parse_amount(Map.get(params, "monthly_amount"))
    }
  end

  defp one_off_item(adjustments, start_date) do
    case Map.get(adjustments, :one_off_amount) do
      %Decimal{} = amount ->
        if Decimal.equal?(amount, 0) do
          []
        else
          [
            %{
              label: "Einmalzahlung",
              amount: amount,
              cadence: :once,
              next_due: Map.get(adjustments, :one_off_date) || start_date,
              source: :scenario,
              until: nil
            }
          ]
        end

      _ ->
        []
    end
  end

  defp monthly_item(adjustments, start_date) do
    case Map.get(adjustments, :monthly_amount) do
      %Decimal{} = amount ->
        if Decimal.equal?(amount, 0) do
          []
        else
          [
            %{
              label: "Monatliche Änderung",
              amount: amount,
              cadence: :monthly,
              next_due: start_date,
              source: :scenario,
              until: nil
            }
          ]
        end

      _ ->
        []
    end
  end

  defp nonzero?(%Decimal{} = value), do: not Decimal.equal?(value, 0)
  defp nonzero?(_), do: false

  defp parse_amount(nil), do: nil
  defp parse_amount(""), do: nil

  defp parse_amount(value) when is_binary(value) do
    normalized =
      value
      |> String.trim()
      |> String.replace(~r/\s/, "")
      |> then(fn trimmed ->
        if String.contains?(trimmed, ",") do
          trimmed |> String.replace(".", "") |> String.replace(",", ".")
        else
          trimmed
        end
      end)

    case Decimal.parse(normalized) do
      {amount, ""} -> amount
      _ -> nil
    end
  end

  defp parse_amount(_), do: nil

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil
end
