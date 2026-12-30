defmodule Finance.Notifications.Alert do
  @moduledoc """
  Builds the push alerts: a dedup `key` and the Telegram message `text`.

  Key and text live together on purpose. The key defines *when this counts as
  the same alert* — budget breach of category 7 in July, the trough predicted
  for 27 August — and getting it out of step with the message the user reads
  is how you end up either spamming or going silent. Anything that changes
  the text's meaning has to change the key too.

  Texts are written for a lock screen: the verdict first, so it survives
  truncation, detail after. Telegram HTML parse mode (see
  `Finance.Notifier.Telegram` for why HTML and not MarkdownV2), so
  interpolated user strings get escaped.
  """

  alias Finance.Liquidity.Forecast
  alias Finance.Money
  alias Finance.Transactions.SubscriptionDetector

  @type t :: %{key: String.t(), text: String.t()}

  @doc """
  A category has spent past its budget for the current period. Keyed per
  category and period (month, quarter or year), so the breach is announced
  once and not on every later import.
  """
  @spec budget_exceeded(map()) :: t()
  def budget_exceeded(budget) do
    %{
      key:
        "budget:#{budget.group.id}:#{Money.budget_period_key(budget.budget_interval, budget.period_start)}",
      text:
        """
        ⚠️ <b>#{escape(budget.group.name)}</b> über Budget

        #{Money.format(budget.current_spend)} von #{Money.format(budget.budget_amount)} · #{round(budget.progress_pct)} %
        #{Money.budget_period_label(budget.budget_interval, budget.period_start)}
        """
        |> String.trim()
    }
  end

  @doc """
  A category deviated from its own 3-month baseline. Keyed per category and
  comparison month — `Finance.Transactions.AnomalyDetector` always looks at
  the last *complete* month, so the key changes once a month at most.
  """
  @spec anomaly(map()) :: t()
  def anomaly(anomaly) do
    %{
      key: "anomaly:#{anomaly.group.id}:#{month_key(anomaly.comparison_month)}",
      text:
        """
        📊 <b>#{escape(anomaly.group.name)}</b> weicht ab

        #{Money.format(anomaly.comparison_spend)} statt #{Money.format(anomaly.baseline_avg)} im Schnitt (#{Money.format_percent(anomaly.delta_pct)})
        #{Money.month_label(anomaly.comparison_month)} · Abweichung #{severity_label(anomaly.severity)}
        """
        |> String.trim()
    }
  end

  @doc """
  A single booking that is far above what the same counterparty usually
  charges. Keyed on the booking id: the same charge is announced once, no
  matter how often the checks run.
  """
  @spec booking_anomaly(map()) :: t()
  def booking_anomaly(anomaly) do
    currency = Money.default_currency(Map.get(anomaly.transaction, :currency))

    %{
      key: "booking-anomaly:#{anomaly.transaction.id}",
      text:
        """
        📈 <b>#{escape(anomaly.counterparty)}</b> ungewöhnlich teuer

        #{Money.format(anomaly.amount, currency)} statt sonst #{Money.format(anomaly.median_amount, currency)} (#{Money.format_percent(anomaly.delta_pct)})
        Buchung vom #{Money.date(anomaly.transaction.booking_date)}
        """
        |> String.trim()
    }
  end

  @doc """
  A recurring series the user hasn't seen flagged yet. Keyed on the
  counterparty alone: a subscription is announced once, and re-detecting it
  every month is not news.

  Incoming series (salary, rent from a tenant) get their own wording — being
  told your salary is a "new subscription" reads like a bug.
  """
  @spec new_subscription(map()) :: t()
  def new_subscription(subscription) do
    %{
      key: subscription_key(subscription),
      text:
        """
        #{headline(subscription)}

        #{Money.format_signed(subscription.median_amount)} #{cadence_label(subscription.cadence)} · nächste Buchung #{Money.date(subscription.next_expected)}
        """
        |> String.trim()
    }
  end

  @doc """
  Dedup key for a subscription alert. Public because
  `Finance.Notifications` records these keys in bulk on first run, to avoid
  announcing a whole imported history as "new".
  """
  @spec subscription_key(map()) :: String.t()
  def subscription_key(%{counterparty: counterparty}) do
    # Keyed on the grouping key, so the bank rewriting the name in a different
    # case doesn't make an already-announced series look new.
    normalized = SubscriptionDetector.normalize_counterparty(counterparty)
    "subscription:" <> String.slice(normalized, 0, 180)
  end

  @doc """
  A recurring payment changed its amount. Keyed on counterparty and the two
  amounts (rounded to whole units), so the same step stays quiet once
  announced while a later step in the same series is still news.
  """
  @spec subscription_price_increase(map()) :: t()
  def subscription_price_increase(subscription) do
    change = subscription.price_anomaly
    currency = Money.default_currency(Map.get(subscription, :currency))

    %{
      key: subscription_price_key(subscription),
      text:
        """
        #{price_headline(subscription)}

        #{Money.format(change.to, currency)} statt #{Money.format(change.from, currency)} (#{Money.format_percent(change.delta_pct)})
        #{cadence_label(subscription.cadence)} · zuletzt #{Money.date(subscription.last_seen)}
        """
        |> String.trim()
    }
  end

  # A raise in a recurring *income* series is good news, not "more expensive".
  defp price_headline(%{direction: :income, counterparty: counterparty}),
    do: "💰 <b>#{escape(counterparty)}</b> ist gestiegen"

  defp price_headline(%{counterparty: counterparty}),
    do: "💸 <b>#{escape(counterparty)}</b> ist teurer geworden"

  @doc """
  Dedup key for a price-change alert. Public for the same seeding reason as
  `subscription_key/1`.
  """
  @spec subscription_price_key(map()) :: String.t()
  def subscription_price_key(%{counterparty: counterparty, price_anomaly: change}) do
    normalized =
      counterparty |> SubscriptionDetector.normalize_counterparty() |> String.slice(0, 160)

    "subscription-price:#{normalized}:#{decimal_key(change.from)}:#{decimal_key(change.to)}"
  end

  # Whole currency units: a bill drifting by a few cents at the same price
  # level must not count as a new step.
  defp decimal_key(%Decimal{} = value),
    do: value |> Decimal.round(0) |> Decimal.to_string(:normal)

  @doc """
  The projected balance drops below the user's reserve. Keyed on the date of
  the trough, so a forecast that keeps predicting the same dip stays quiet
  while a *new* dip on another date gets through. A trough on the first day
  of the window is a shortfall that has already begun; its date moves with
  every run, so it is keyed on the month instead and repeated at most once a
  month.

  Names the expected booking that first pushes the balance under the
  threshold: a warning without the debit behind it leaves the reader to guess
  which payment to move.
  """
  @spec low_liquidity(Forecast.t(), Decimal.t()) :: t()
  def low_liquidity(forecast, %Decimal{} = threshold) do
    low = forecast.low_point
    trigger = triggering_event(forecast, threshold)

    %{
      key: liquidity_key(forecast),
      text:
        """
        🔻 <b>Liquiditätswarnung</b>

        Am #{Money.date(low.date)} nur noch #{Money.format(low.balance)}
        #{trigger_line(trigger)}Schwelle #{Money.format(threshold)} · heute #{Money.format(forecast.opening_balance)}
        """
        |> String.trim()
    }
  end

  @doc """
  A contract's cancellation deadline is coming up. Keyed per contract and
  deadline, so each deadline is announced once and a renewed term (a new
  deadline) is announced again.
  """
  @spec contract_deadline(map(), %{deadline: Date.t(), ends_on: Date.t()}) :: t()
  def contract_deadline(contract, %{deadline: deadline, ends_on: ends_on}) do
    %{
      key: "contract-deadline:#{contract.id}:#{Date.to_iso8601(deadline)}",
      text:
        """
        ⏰ <b>#{escape(contract.name)}</b>: kündigen bis #{Money.date(deadline)}

        Sonst #{contract_outcome(contract, ends_on)}
        """
        |> String.trim()
    }
  end

  defp contract_outcome(%{notice_basis: "month_end"}, ends_on),
    do: "läuft der Vertrag über den #{Money.date(ends_on)} hinaus weiter."

  defp contract_outcome(%{renewal_months: months}, ends_on) when is_integer(months),
    do: "verlängert sich der Vertrag nach dem #{Money.date(ends_on)} um #{months} Monate."

  defp contract_outcome(_contract, ends_on),
    do: "läuft der Vertrag bis #{Money.date(ends_on)}."

  defp liquidity_key(%{low_point: %{date: date}, start_date: date}),
    do: "liquidity:ongoing:#{Calendar.strftime(date, "%Y-%m")}"

  defp liquidity_key(%{low_point: low}), do: "liquidity:#{Date.to_iso8601(low.date)}"

  # Only a debit that crosses the threshold counts. When the balance already
  # starts below it there is no crossing, and the first event below the line
  # could just as well be an income.
  defp triggering_event(forecast, threshold) do
    if Decimal.lt?(forecast.opening_balance, threshold) do
      nil
    else
      Enum.find(forecast.events, &Decimal.lt?(&1.balance_after, threshold))
    end
  end

  defp trigger_line(nil), do: ""

  defp trigger_line(event) do
    "Ausgelöst durch #{escape(event.label)} am #{Money.date(event.date)} " <>
      "(#{Money.format_signed(event.amount)})\n"
  end

  defp headline(%{direction: :income, counterparty: counterparty}),
    do: "💰 Regelmäßiger Eingang erkannt: <b>#{escape(counterparty)}</b>"

  defp headline(%{counterparty: counterparty}),
    do: "🔁 Neues Abo erkannt: <b>#{escape(counterparty)}</b>"

  defp severity_label(:high), do: "hoch"
  defp severity_label(:medium), do: "mittel"

  defp cadence_label(:biweekly), do: "zweiwöchentlich"
  defp cadence_label(:monthly), do: "monatlich"
  defp cadence_label(:quarterly), do: "quartalsweise"
  defp cadence_label(:semi_annual), do: "halbjährlich"
  defp cadence_label(:annual), do: "jährlich"

  defp month_key(%Date{} = date),
    do: "#{date.year}-#{String.pad_leading(to_string(date.month), 2, "0")}"

  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
