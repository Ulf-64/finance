defmodule Finance.Contracts.PriceAlert do
  @moduledoc """
  Builds the notification text for a contract whose price moved.

  Written for a phone lock screen: the verdict has to survive truncation, so
  the contract name and the direction come first and the detail follows.

  Numbers go through `Finance.Money` rather than `FinanceWeb.Format` — the web
  app depends on `finance`, not the other way round, so the domain can't reach
  for the web formatter.
  """

  alias Finance.Contracts.PriceHistory
  alias Finance.Money

  @doc """
  Renders the alert for `contract` given its analyzed `history`.
  Telegram HTML parse mode, so the few interpolated strings get escaped.
  """
  @spec message(map(), PriceHistory.t()) :: String.t()
  def message(contract, history) do
    [
      headline(contract, history),
      "",
      change_line(history),
      context_line(contract, history)
    ]
    |> Enum.concat(total_line(history))
    |> Enum.join("\n")
  end

  defp headline(contract, %{trend: :rising}),
    do: "📈 <b>#{escape(contract.name)}</b> ist teurer geworden"

  defp headline(contract, %{trend: :falling}),
    do: "📉 <b>#{escape(contract.name)}</b> ist günstiger geworden"

  defp change_line(history) do
    "#{Money.format(history.previous_amount)} → <b>#{Money.format(history.latest_amount)}</b>" <>
      " (#{delta(history)})"
  end

  defp delta(%{steps: steps} = history) do
    case List.last(steps) do
      %{delta: %Decimal{} = d} ->
        "#{Money.format_signed(d)}, #{Money.format_percent(history.latest_delta_pct)}"

      _ ->
        Money.format_percent(history.latest_delta_pct)
    end
  end

  defp context_line(_contract, history) do
    date =
      case List.last(history.steps) do
        %{date: %Date{} = d} -> Money.date(d)
        _ -> "—"
      end

    "Buchung vom #{date} · #{cadence(history.cadence)}"
  end

  # Only worth a line once it differs from the step-over-step change, i.e. when
  # there are at least three bookings to span.
  defp total_line(%{total_delta_pct: nil}), do: []

  defp total_line(%{total_delta_pct: total, latest_delta_pct: latest}) when total == latest,
    do: []

  defp total_line(%{total_delta_pct: total, first_amount: first}),
    do: ["Seit Beginn (#{Money.format(first)}): #{Money.format_percent(total)}"]

  defp cadence(:monthly), do: "monatlich"
  defp cadence(:biweekly), do: "zweiwöchentlich"
  defp cadence(:quarterly), do: "quartalsweise"
  defp cadence(:semi_annual), do: "halbjährlich"
  defp cadence(:annual), do: "jährlich"
  defp cadence(_), do: "Rhythmus offen"

  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
