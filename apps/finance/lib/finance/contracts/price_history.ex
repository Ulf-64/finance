defmodule Finance.Contracts.PriceHistory do
  @moduledoc """
  Price development of a curated contract series.

  Where `Finance.Transactions.SubscriptionDetector` answers "is this
  recurring, and does the latest booking deviate from the median?", this
  answers the question a contract renegotiation actually needs: *what did
  this cost me each time, and in which direction is it moving?*

  Two differences from the detector's `price_anomaly`:

    * **Step by step, not against a median.** An insurance premium creeping
      up 3% every year never deviates far from its own median, so a
      median-based check stays quiet while the price doubles over a decade.
      Consecutive comparison catches exactly that.
    * **A low threshold.** The detector uses 10% to avoid crying wolf on
      noisy monthly bills. A contract is a fixed price, so anything beyond
      `@stable_pct` is a real change worth a phone call.

  All comparisons run on *absolute* amounts: bookings are signed (expenses
  negative), but "got more expensive" means the magnitude grew.
  """

  alias Finance.Transactions.SubscriptionDetector

  # Below this, consecutive amounts count as unchanged. Covers cent-level
  # rounding and the odd fee adjustment without labelling it a trend.
  @stable_pct 2.0

  @type step :: %{
          date: Date.t(),
          amount: Decimal.t(),
          delta: Decimal.t() | nil,
          delta_pct: float() | nil
        }

  @type t :: %{
          occurrences: non_neg_integer(),
          cadence: SubscriptionDetector.cadence() | nil,
          steps: [step()],
          first_amount: Decimal.t() | nil,
          previous_amount: Decimal.t() | nil,
          latest_amount: Decimal.t() | nil,
          latest_delta_pct: float() | nil,
          total_delta_pct: float() | nil,
          trend: :rising | :falling | :stable | :unknown
        }

  @doc """
  Analyzes `transactions` (any order; must expose `:booking_date` and
  `:amount`) as one contract series.

  With fewer than two bookings there is nothing to compare, so `trend` is
  `:unknown` — the UI shows "zu wenig Historie" rather than a false all-clear.
  """
  @spec analyze([map()]) :: t()
  def analyze(transactions) when is_list(transactions) do
    sorted = Enum.sort_by(transactions, & &1.booking_date, Date)
    steps = build_steps(sorted)

    first = List.first(sorted)
    latest = List.last(sorted)
    previous = if length(sorted) >= 2, do: Enum.at(sorted, -2)

    latest_delta_pct = steps |> List.last() |> then(&(&1 && &1.delta_pct))
    total_delta_pct = total_delta_pct(first, latest)

    %{
      occurrences: length(sorted),
      cadence: SubscriptionDetector.cadence_of(sorted),
      steps: steps,
      first_amount: first && first.amount,
      previous_amount: previous && previous.amount,
      latest_amount: latest && latest.amount,
      latest_delta_pct: latest_delta_pct,
      total_delta_pct: total_delta_pct,
      trend: trend(latest_delta_pct)
    }
  end

  @doc """
  The percentage threshold below which a change counts as unchanged.
  """
  @spec stable_pct() :: float()
  def stable_pct, do: @stable_pct

  # Each booking with its delta to the *previous* booking. The first step has
  # no predecessor, hence nil deltas.
  defp build_steps([]), do: []

  defp build_steps([first | _] = sorted) do
    rest =
      sorted
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [prev, curr] ->
        %{
          date: curr.booking_date,
          amount: curr.amount,
          delta: abs_delta(prev.amount, curr.amount),
          delta_pct: delta_pct(prev.amount, curr.amount)
        }
      end)

    [%{date: first.booking_date, amount: first.amount, delta: nil, delta_pct: nil} | rest]
  end

  # Signed change in magnitude: -450 → -480 yields +30 ("30 € teurer").
  defp abs_delta(from, to) do
    Decimal.sub(Decimal.abs(to), Decimal.abs(from))
  end

  defp delta_pct(from, to) do
    abs_from = Decimal.abs(from)

    # A zero predecessor has no meaningful percentage basis (a reversal or a
    # free introductory period). Report no percentage rather than infinity.
    if Decimal.equal?(abs_from, 0) do
      nil
    else
      abs_from
      |> then(&Decimal.div(abs_delta(from, to), &1))
      |> Decimal.mult(100)
      |> Decimal.to_float()
      |> Float.round(1)
    end
  end

  defp total_delta_pct(first, latest) when first == latest, do: nil
  defp total_delta_pct(nil, _latest), do: nil
  defp total_delta_pct(_first, nil), do: nil
  defp total_delta_pct(first, latest), do: delta_pct(first.amount, latest.amount)

  defp trend(nil), do: :unknown

  defp trend(delta_pct) do
    cond do
      delta_pct > @stable_pct -> :rising
      delta_pct < -@stable_pct -> :falling
      true -> :stable
    end
  end
end
