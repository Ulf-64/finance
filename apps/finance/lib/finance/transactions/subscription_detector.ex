defmodule Finance.Transactions.SubscriptionDetector do
  @moduledoc """
  Recurring-payment detection without schema changes.

  Operates on a list of transaction-like maps (must expose `:booking_date`,
  `:amount`, `:payee`, `:payer`; `:iban` and `:transaction_type` are
  optional). Groups SEPA direct debits by the creditor's IBAN and everything
  else by `grouping_key/1` — the direction-aware counterparty, folded to
  lower case with whitespace collapsed — analyzes the time series per group, and emits a `subscription`
  record when the pattern matches one of the supported cadences and the
  amounts are reasonably stable.

  No persistence, no ML — simple median-interval statistics. Cheap enough
  for typical personal-finance scale (re-runs on every call).

  ## Detection criteria

    * **Cadence** — median day-diff between consecutive bookings falls into one
      of `monthly | quarterly | semi_annual | annual` (see `@cadences`).
    * **Occurrences** — at least 3 bookings (= 2 intervals) for short cadences,
      at least 2 (= 1 interval) for `semi_annual` / `annual`.
    * **Amount stability** — max deviation from the median amount within ±25%
      of `|median|`. Stricter brackets translate into the `:stability` field
      (`:very_stable` < 2%, `:stable` < 10%, anything between 10–25% still
      counts but is dropped above 25%).

  The result is sorted by absolute monthly impact descending, so the most
  consequential subscriptions surface first.
  """

  @cadences [
    # {name, allowed range in days, occurrences-per-year, min-occurrences-to-qualify}
    # Biweekly range goes up to 17 days because SEPA Daueraufträge shift
    # to the next bank day when the regular date falls on a weekend/holiday.
    {:biweekly, 12..17, 26, 3},
    {:monthly, 27..33, 12, 3},
    {:quarterly, 85..95, 4, 3},
    {:semi_annual, 170..190, 2, 2},
    {:annual, 350..380, 1, 2}
  ]

  @max_variance_pct 25.0

  @type cadence :: :biweekly | :monthly | :quarterly | :semi_annual | :annual
  @type stability :: :very_stable | :stable | :variable
  @type direction :: :income | :expense
  @type status :: :active | :cancelled
  @type price_anomaly :: %{from: Decimal.t(), to: Decimal.t(), delta_pct: float()} | nil

  @type subscription :: %{
          counterparty: String.t(),
          cadence: cadence(),
          occurrences: pos_integer(),
          median_amount: Decimal.t(),
          amount_variance_pct: float(),
          stability: stability(),
          last_seen: Date.t(),
          next_expected: Date.t(),
          monthly_equivalent: Decimal.t(),
          direction: direction(),
          status: status(),
          price_anomaly: price_anomaly(),
          iban: String.t() | nil,
          grouping_keys: [String.t()]
        }

  # A "price hike" is the latest booking deviating from the historical median
  # by more than this threshold. Same magnitude as `:stable` upper-bound so
  # we don't flag a price-anomaly on a sub that's marked `:very_stable`.
  @price_anomaly_pct 10.0

  # Two consecutive bookings within this share of each other count as the
  # same price level when looking for a persistent price change (see
  # `detect_level_change/1`).
  @level_tolerance_pct 10.0

  # Outlier detection via Median Absolute Deviation (MAD) — a robust
  # statistic that's not influenced by the outlier itself (unlike standard
  # deviation). The transaction is an outlier if its deviation from the
  # median is more than `@outlier_mad_threshold` MADs away.
  #
  # Without outlier filtering, one big bonus payment ruins the variance
  # check and the whole recurring pattern is rejected.
  #
  # k=5 is conservative for personal-finance data — we'd rather keep a
  # bumpy-but-real Stadtwerke series than chop salaries down to nothing.
  @outlier_mad_threshold 5.0

  # Floor under the MAD rule: no matter how many MADs away it lands, a
  # payment within this share of the median is not an outlier.
  #
  # MAD is purely relative to how tight the series already is, and a salary
  # can be tight to the cent. Without a floor, a €3.000 salary varying by a
  # euro or two makes MAD ≈ 1.35 — so a €12 raise sits 9 MADs out and the
  # newest payment gets discarded as a bonus, which strands `last_seen` a
  # month in the past. Measured on that shape, everything above ~€7 was
  # dropped, including a €200 change worth 6.7%.
  #
  # 30% keeps what the filter is actually for — Weihnachtsgeld, a bonus
  # baked into the salary booking, a Jahresabrechnung among monthly
  # Abschläge are all far beyond it — while a raise or a payroll adjustment
  # stays in the series. This also subsumes the old MAD = 0 special case
  # (identical amounts), which used exactly this threshold on its own.
  @outlier_min_pct 0.3

  # A subscription is considered cancelled once the time since the last
  # booking exceeds 1.5× the median interval — i.e. one half-period past
  # the next expected payment with no follow-up. Stricter would let
  # missed-by-a-week subs disappear; looser would keep zombie subs alive
  # in the active list indefinitely.
  @cancelled_overdue_factor 1.5

  @doc """
  Runs detection over `transactions` and returns the list of recognized
  subscriptions sorted by absolute monthly impact descending.

  Options:
    * `:as_of` — reference date for status (`:active` / `:cancelled`)
      computation. Defaults to `Date.utc_today/0`. Tests should pass this
      explicitly so they don't drift as wall-clock time moves.
    * `:own_ibans` — IBANs of the user's own accounts. A booking to or from
      one of them counts as a self-transfer even when the bank leaves one of
      the name fields empty (see `self_transfer?/1`).
  """
  @spec detect([map()], keyword()) :: [subscription()]
  def detect(transactions, opts \\ []) when is_list(transactions) do
    as_of = Keyword.get(opts, :as_of, Date.utc_today())
    own_ibans = opts |> Keyword.get(:own_ibans, []) |> MapSet.new(&normalize_iban/1)

    transactions
    |> Enum.map(&mark_own_account(&1, own_ibans))
    |> Enum.filter(&detectable?/1)
    |> Enum.group_by(&detection_key/1)
    |> Enum.flat_map(&detect_in_group(&1, as_of))
    |> Enum.sort_by(&abs_monthly_float/1, :desc)
  end

  @doc """
  The key a transaction is grouped under — `counterparty/1` folded to lower
  case with runs of whitespace collapsed.

  Banks are not consistent about how they write a counterparty. One real
  payroll history carried `INNOQ DEUTSCHLAND GMBH`, `innoQ Deutschland GmbH`
  and `INNOQ DEUTSCHLAND  GMBH` (two spaces) across consecutive months, which
  split a single salary into three series: the largest looked cancelled
  because it stopped in April, and the two others were too short to show a
  pattern at all.

  Case and whitespace are the only things folded. Anything beyond that —
  `Allianz Vers.-AG RG 4711` vs. `ALLIANZ VERSICHERUNGS-AG 0815` — is a
  judgement call the user makes explicitly, via `Finance.Contract`.
  """
  @spec grouping_key(map()) :: String.t() | nil
  def grouping_key(transaction) do
    case counterparty(transaction) do
      nil -> nil
      label -> normalize_counterparty(label)
    end
  end

  @doc """
  Folds an already-derived counterparty label to its grouping key, for
  callers holding a stored label (a contract's counterparty, a dismissal)
  that has to be compared against a freshly detected one.
  """
  @spec normalize_counterparty(String.t()) :: String.t()
  def normalize_counterparty(label) when is_binary(label) do
    label
    |> String.downcase()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  @doc """
  Classifies the cadence of a single, already-grouped series — for callers
  that curate the series themselves instead of relying on counterparty
  grouping (see `Finance.Contracts`). Returns `nil` when the median interval
  matches no known cadence or there are too few bookings.
  """
  @spec cadence_of([map()]) :: cadence() | nil
  def cadence_of(transactions) when is_list(transactions) do
    case transactions |> Enum.sort_by(& &1.booking_date, Date) |> classify_cadence() do
      {:ok, {name, _median_days, _per_year}} -> name
      :error -> nil
    end
  end

  # A SEPA direct debit is drawn by the creditor onto its own account, so
  # the IBAN identifies the creditor even when the bank rewrites its name.
  # Real case: "SWB Service-, Wohnungsvermietungs- und ." became
  # "SWB-Service- Wohnungsvermietungs- und -baugesellschaft mbH" and split
  # one monthly debit into a "cancelled" series and one too short to count.
  #
  # Direct debits only: card payments and ELV debits (a card at a terminal,
  # settled as a debit) carry the payment processor's IBAN, which real data
  # shares across dozens of unrelated merchants. Everything else keeps the
  # name-based `grouping_key/1`.
  # An assigned merchant (`Finance.Merchants.Assignments`) is the user's own
  # grouping and beats the direct-debit IBAN.
  defp detection_key(tx) do
    if sepa_direct_debit?(tx) and is_nil(assigned_merchant(tx)),
      do: {:iban, tx.iban},
      else: grouping_key(tx)
  end

  defp sepa_direct_debit?(%{amount: amount} = tx) do
    type = Map.get(tx, :transaction_type)
    iban = Map.get(tx, :iban)

    Decimal.negative?(amount) and is_binary(iban) and iban != "" and is_binary(type) and
      type =~ ~r/lastschrift/i and not (type =~ ~r/elv/i)
  end

  defp detectable?(%{booking_date: %Date{}, amount: %Decimal{}} = t) do
    counterparty(t) != nil
  end

  defp detectable?(_), do: false

  # Direction-aware counterparty selection.
  #
  # In German banking exports, both `payer` (Zahlungspflichtige*r) and
  # `payee` (Zahlungsempfänger*in) can be populated regardless of direction:
  # for incoming payments, `payer` = sender (the meaningful counterparty)
  # and `payee` = you; for outgoing it's the reverse. Preferring `payee`
  # blindly bucketed every incoming payment under YOUR name — salary
  # mixed with refunds and gifts, variance check destroyed.
  #
  # We use the amount sign to pick the "other" party. Self-transfers
  # (Dauerauftrag from one own account to another) get special treatment
  # because the user's name appears on both sides — see `self_transfer?/1`.
  # Public so `Finance.Contracts` can label a manually curated series with the
  # same counterparty string this module would derive.
  @spec counterparty(map()) :: String.t() | nil
  def counterparty(%{amount: %Decimal{} = amount} = tx) do
    cond do
      merchant = assigned_merchant(tx) ->
        merchant

      self_transfer?(tx) ->
        self_transfer_label(Map.get(tx, :iban), amount) || directional_name(tx, amount)

      true ->
        directional_name(tx, amount)
    end
  end

  def counterparty(_), do: nil

  defp assigned_merchant(tx) do
    case Map.get(tx, :merchant) do
      merchant when is_binary(merchant) and merchant != "" -> merchant
      _none -> nil
    end
  end

  defp directional_name(tx, amount) do
    if Decimal.negative?(amount) do
      first_non_blank(tx.payee, tx.payer)
    else
      first_non_blank(tx.payer, tx.payee)
    end
  end

  @doc """
  True for a transfer between the user's own accounts.

  A self-transfer (e.g. standing order from a joint account to a personal
  one) has the user's name on BOTH sides. Strict equality misses joint-
  vs-single variants like "Jonas Hinrichs und Lena Hinrichs" ↔ "Jonas
  Hinrichs"; instead we look for ≥2 shared name tokens (first + last).
  One shared token (e.g. shared surname between spouses) is NOT a self-
  transfer.
  """
  @spec self_transfer?(map()) :: boolean()
  def self_transfer?(%{own_account?: true}), do: true

  def self_transfer?(%{payer: payer, payee: payee})
      when is_binary(payer) and is_binary(payee) do
    payer_set = payer |> name_tokens() |> MapSet.new()
    payee_set = payee |> name_tokens() |> MapSet.new()

    payer_set
    |> MapSet.intersection(payee_set)
    |> MapSet.size()
    |> Kernel.>=(2)
  end

  def self_transfer?(_), do: false

  # The name check above needs both names, but some banks leave the user's
  # own side empty. Real case: DKB fills no payer on ~95% of its bookings, so
  # a monthly Dauerauftrag to the user's own Trade Republic account landed in
  # one "Jonas Hinrichs" group with ~140 unrelated transfers and was rejected.
  defp mark_own_account(tx, own_ibans) do
    case Map.get(tx, :iban) do
      iban when is_binary(iban) and iban != "" ->
        if MapSet.member?(own_ibans, normalize_iban(iban)),
          do: Map.put(tx, :own_account?, true),
          else: tx

      _ ->
        tx
    end
  end

  defp normalize_iban(iban), do: iban |> String.replace(~r/\s+/u, "") |> String.upcase()

  defp name_tokens(name) do
    name
    |> String.downcase()
    |> String.split(~r/[\s,\.\/&]+/, trim: true)
    |> Enum.reject(&(&1 in ["und", "and", "u"]))
  end

  # Renders an IBAN as a short, readable label. Last 4 digits are unique
  # enough for personal use and avoid littering the UI with a 22-char IBAN.
  #
  # The direction is part of the label because an own account is normally
  # used in both directions: a Dauerauftrag goes out to it while transfers
  # come back from it. Keyed on the IBAN alone, both directions land in one
  # group, the group median falls between the two amounts (they sit on
  # opposite sides of zero), and the variance check then rejects *both*
  # series. Real case: a monthly -200 € Nebenkosten standing order plus
  # monthly +2.700 € Umbuchungen on the same account — neither showed up.
  defp self_transfer_label(iban, %Decimal{} = amount)
       when is_binary(iban) and byte_size(iban) >= 4 do
    # Outgoing keeps the plain label: it's the far more common case, and
    # existing dismissals and contracts are stored under that spelling.
    suffix = if Decimal.negative?(amount), do: "", else: " · Eingang"

    "Eigenkonto · " <> String.slice(iban, -4..-1) <> suffix
  end

  defp self_transfer_label(_, _), do: nil

  defp first_non_blank(primary, _fallback) when is_binary(primary) and primary != "", do: primary
  defp first_non_blank(_, fallback) when is_binary(fallback) and fallback != "", do: fallback
  defp first_non_blank(_, _), do: nil

  defp detect_in_group({_key, transactions}, as_of) do
    sorted = Enum.sort_by(transactions, & &1.booking_date, Date)
    # Label the group with the newest booking's spelling: when a bank switches
    # how it writes the name, the current one is what the user recognizes.
    counterparty = sorted |> List.last() |> counterparty()
    filtered = filter_amount_outliers(sorted)

    case try_split_two_monthlies(counterparty, filtered, as_of) do
      {:split, subs} ->
        subs

      :no_split ->
        run_single_detection(counterparty, sorted, filtered, as_of)
    end
  end

  defp run_single_detection(counterparty, sorted, filtered, as_of) do
    with {:ok, {cadence, median_days, per_year}} <- classify_cadence_robust(sorted, filtered),
         true <- length(filtered) >= min_occurrences_for(cadence),
         subscription <-
           build(counterparty, filtered, cadence, median_days, per_year, as_of, sorted),
         true <- subscription.amount_variance_pct <= @max_variance_pct do
      [subscription]
    else
      _ -> []
    end
  end

  # Two monthly standing orders to the same own-account look like a single
  # biweekly schedule by raw interval analysis (each pair is ~14 days apart).
  # The tell is the day-of-month distribution: real biweekly drifts through
  # the month (Tag 1, 15, 29, 12, ...), while two-monthlies stay anchored
  # on two distinct days (Tag 1, 15, 1, 15, ...).
  #
  # Heuristic gate (all required, so the regular biweekly Sparplan case is
  # not affected):
  #   - The group is a self-transfer (IBAN-keyed counterparty)
  #   - All amounts are identical (a Dauerauftrag has a fixed amount)
  #   - At least 4 bookings, alternating split → ≥2 per cluster
  #   - Each cluster's day-of-month is tight (spread ≤ 7) and the two
  #     cluster centers are ≥7 days apart
  defp try_split_two_monthlies(counterparty, transactions, as_of) do
    with true <- self_transfer_counterparty?(counterparty),
         true <- length(transactions) >= 4,
         true <- same_amount?(transactions),
         {:ok, early, late} <- alternating_split(transactions),
         true <- distinct_day_clusters?(early, late) do
      {:split,
       [
         build_split_monthly_sub(counterparty, early, as_of),
         build_split_monthly_sub(counterparty, late, as_of)
       ]}
    else
      _ -> :no_split
    end
  end

  defp self_transfer_counterparty?(counterparty) do
    is_binary(counterparty) and String.starts_with?(counterparty, "Eigenkonto · ")
  end

  defp same_amount?(transactions) do
    transactions
    |> Enum.map(& &1.amount)
    |> Enum.uniq()
    |> length()
    |> Kernel.==(1)
  end

  # Splits sorted-by-date transactions into two interleaved sequences.
  # Sorted [a, b, c, d, e, f] → early=[a, c, e], late=[b, d, f].
  defp alternating_split(transactions) do
    sorted = Enum.sort_by(transactions, & &1.booking_date, Date)

    {early_tagged, late_tagged} =
      sorted
      |> Enum.with_index()
      |> Enum.split_with(fn {_, i} -> rem(i, 2) == 0 end)

    early = Enum.map(early_tagged, fn {tx, _} -> tx end)
    late = Enum.map(late_tagged, fn {tx, _} -> tx end)

    if length(early) >= 2 and length(late) >= 2 do
      {:ok, early, late}
    else
      :error
    end
  end

  defp distinct_day_clusters?(early, late) do
    early_days = Enum.map(early, & &1.booking_date.day)
    late_days = Enum.map(late, & &1.booking_date.day)

    early_spread = Enum.max(early_days) - Enum.min(early_days)
    late_spread = Enum.max(late_days) - Enum.min(late_days)

    early_median = median_int(early_days)
    late_median = median_int(late_days)

    # With < 6 bookings the alternating split puts only 2 data points per
    # cluster — not enough to see whether a real biweekly's day-of-month
    # is drifting. Require exact-day identity in that range (spread = 0).
    # With ≥6 bookings the drift in a real biweekly becomes large enough
    # that an honest two-monthly pattern still has spread ≤ 7 while real
    # biweekly does not.
    total = length(early) + length(late)
    max_spread = if total >= 6, do: 7, else: 0

    early_spread <= max_spread and late_spread <= max_spread and
      abs(early_median - late_median) >= 7
  end

  defp build_split_monthly_sub(counterparty, transactions, as_of) do
    sorted = Enum.sort_by(transactions, & &1.booking_date, Date)
    median_day = sorted |> Enum.map(& &1.booking_date.day) |> median_int()
    label = counterparty <> " · Tag #{median_day}"

    # Cadence is :monthly by construction — the split heuristic only fires
    # for clusters anchored on a single day-of-month. Force median_days=30
    # to avoid weird gap calculations when the user has irregular history.
    build(label, sorted, :monthly, 30, 12, as_of, sorted)
  end

  # Cadence detection has to walk a fine line around outliers:
  #
  # * If a bonus appears as an EXTRA row between two regular monthly
  #   payments, the filtered dates form a clean monthly sequence and the
  #   unfiltered dates have an off-rhythm interval. → Prefer filtered.
  # * If a bonus REPLACES a regular payment on its normal monthly slot
  #   (real-world salary case — employer pays salary+bonus together once),
  #   filtering that month leaves a 60-day gap in the otherwise-monthly
  #   sequence. → Need unfiltered dates.
  #
  # We can't tell these apart ahead of time, so we try filtered first and
  # fall back to unfiltered. The `min_occurrences_for/1` gate in
  # `detect_in_group/2` keeps the fallback from picking up sequences with
  # too few inliers to support the chosen cadence.
  defp classify_cadence_robust(all_sorted, filtered) do
    case classify_cadence(filtered) do
      {:ok, _} = ok -> ok
      :error -> classify_cadence(all_sorted)
    end
  end

  defp min_occurrences_for(cadence) do
    Enum.find_value(@cadences, fn {name, _, _, m} -> if name == cadence, do: m end)
  end

  # Drops transactions whose amount is statistically far from the per-group
  # median (MAD-based; see `@outlier_mad_threshold` and
  # `@outlier_fallback_pct`). Catches both bonus payments riding on top of
  # a regular salary AND Jahresabrechnungen among monthly Abschläge,
  # without rejecting normal variation like Stadtwerke seasonal drift.
  #
  # No-ops in two edge cases: median amount of 0 (would divide by zero),
  # and lists shorter than 3 entries (too little signal to call anything
  # an outlier; let cadence/min-occurrences gates do the rejection).
  defp filter_amount_outliers(transactions) when length(transactions) < 3, do: transactions

  defp filter_amount_outliers(transactions) do
    amounts = Enum.map(transactions, & &1.amount)
    median = median_decimal(amounts)
    abs_median = Decimal.abs(median)

    if Decimal.equal?(abs_median, 0) do
      transactions
    else
      mad = mad_decimal(amounts, median)
      Enum.reject(transactions, &outlier?(&1.amount, median, abs_median, mad))
    end
  end

  # Median Absolute Deviation: median of |amount - global_median|.
  # Standard robust dispersion measure; robust because the outlier itself
  # gets sorted out into the tail when computing the inner median.
  defp mad_decimal(amounts, median) do
    amounts
    |> Enum.map(fn a -> a |> Decimal.sub(median) |> Decimal.abs() end)
    |> median_decimal()
  end

  # Both gates must agree: far from the median in absolute terms (`@outlier_min_pct`)
  # *and* far relative to how much this series normally moves (`@outlier_mad_threshold`).
  # With MAD = 0 the second gate is undefined and the percentage alone decides.
  defp outlier?(amount, median, abs_median, mad) do
    deviation = amount |> Decimal.sub(median) |> Decimal.abs()
    ratio = deviation |> Decimal.div(abs_median) |> Decimal.to_float()

    ratio > @outlier_min_pct and mad_outlier?(deviation, mad)
  end

  defp mad_outlier?(deviation, mad) do
    if Decimal.equal?(mad, 0) do
      true
    else
      mad_units = deviation |> Decimal.div(mad) |> Decimal.to_float()
      mad_units > @outlier_mad_threshold
    end
  end

  defp classify_cadence(transactions) do
    diffs = transaction_diffs(transactions)

    case diffs do
      [] ->
        :error

      _ ->
        median = median_int(diffs)
        count = length(transactions)

        Enum.find_value(@cadences, :error, fn {name, range, per_year, min_occ} ->
          if median in range and count >= min_occ do
            {:ok, {name, median, per_year}}
          end
        end)
    end
  end

  defp transaction_diffs(transactions) do
    transactions
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [a, b] -> Date.diff(b.booking_date, a.booking_date) end)
  end

  defp build(counterparty, transactions, cadence, median_days, per_year, as_of, raw) do
    amounts = Enum.map(transactions, & &1.amount)
    median_amount = median_decimal(amounts)
    variance = variance_pct(amounts, median_amount)
    last = List.last(transactions)
    level_change = detect_level_change(raw)

    # When the newest booking is an outlier the filtered series ends a period
    # early (documented in `build/7`). A persistent new price level is the
    # exception: the booking is real, and anchoring on it keeps the
    # subscription `:active` instead of letting it look cancelled because the
    # price change was filtered away.
    anchor =
      if level_change do
        raw |> Enum.sort_by(& &1.booking_date, Date) |> List.last()
      else
        last
      end

    monthly_eq =
      median_amount
      |> Decimal.mult(Decimal.new(per_year))
      |> Decimal.div(Decimal.new(12))
      |> Decimal.round(2)

    %{
      counterparty: counterparty,
      cadence: cadence,
      occurrences: length(transactions),
      median_amount: median_amount,
      amount_variance_pct: variance,
      stability: stability_class(variance),
      last_seen: anchor.booking_date,
      next_expected: Date.add(anchor.booking_date, median_days),
      monthly_equivalent: monthly_eq,
      direction: if(Decimal.negative?(median_amount), do: :expense, else: :income),
      status: status(anchor.booking_date, median_days, as_of),
      price_anomaly: detect_price_anomaly(amounts, median_amount, last.amount) || level_change,
      iban: self_transfer_iban(transactions),
      # Name keys of every booking in the series. A direct debit is grouped by
      # IBAN, so the series can span several spellings of the creditor while
      # `counterparty` carries only the newest; callers that match bookings
      # by name (the liquidity forecast) need all of them.
      grouping_keys: raw |> Enum.map(&grouping_key/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    }
  end

  # Only self-transfer groups get an `iban` — the counterparty label there
  # ("Eigenkonto · 2400") doesn't appear in transaction text fields, so the
  # UI needs the raw IBAN to drive the click-through search. For regular
  # subscriptions (Netflix, salary, etc.) the counterparty itself is the
  # right search term, so `iban` stays nil.
  defp self_transfer_iban(transactions) do
    if Enum.all?(transactions, &self_transfer?/1) do
      transactions |> hd() |> Map.get(:iban)
    end
  end

  # Compares the latest booking against the historical median (over the
  # earlier bookings). Returns `nil` unless the latest deviates by more than
  # `@price_anomaly_pct`. "Direction-aware": for expenses (negative median),
  # an *increase in absolute spend* is the noteworthy case — for income, an
  # *increase in receipt* is. Either way, what we report is the latest
  # absolute amount vs. the historical median absolute amount.
  defp detect_price_anomaly(amounts, _median, _last) when length(amounts) < 3, do: nil

  defp detect_price_anomaly(amounts, _median_overall, latest) do
    historical = Enum.drop(amounts, -1)
    historical_median = median_decimal(historical)

    if Decimal.equal?(historical_median, 0) do
      nil
    else
      abs_hist = Decimal.abs(historical_median)
      abs_latest = Decimal.abs(latest)

      delta_pct =
        abs_latest
        |> Decimal.sub(abs_hist)
        |> Decimal.div(abs_hist)
        |> Decimal.mult(100)
        |> Decimal.to_float()

      if abs(delta_pct) > @price_anomaly_pct do
        %{from: historical_median, to: latest, delta_pct: Float.round(delta_pct, 1)}
      end
    end
  end

  # `detect_price_anomaly/3` sees only the filtered series, so a price change
  # large enough to be dropped as an outlier (the outlier floor is 30 %) would
  # go unreported: the user keeps seeing the old amount as the subscription's
  # price. Raises and drops are treated alike; only the notification is
  # limited to raises. A change only counts here once it has persisted for
  # two bookings —
  # that distinguishes a new price level from a one-off bonus or annual
  # settlement, which is exactly what the outlier filter was built to hide.
  defp detect_level_change(transactions) when length(transactions) < 4, do: nil

  defp detect_level_change(transactions) do
    sorted = Enum.sort_by(transactions, & &1.booking_date, Date)
    latest = List.last(sorted)
    previous = Enum.at(sorted, -2)
    historical_median = sorted |> Enum.drop(-2) |> Enum.map(& &1.amount) |> median_decimal()

    cond do
      Decimal.equal?(historical_median, 0) ->
        nil

      Decimal.negative?(latest.amount) != Decimal.negative?(previous.amount) ->
        nil

      # The last two bookings are not the same level — the latest is still a
      # one-off, not a new price.
      # Both directions: a latest booking far *below* the previous one does
      # not confirm the previous level either.
      abs(relative_deviation(previous.amount, latest.amount)) > @level_tolerance_pct ->
        nil

      true ->
        delta = relative_deviation(historical_median, latest.amount)

        if abs(delta) > @price_anomaly_pct do
          %{
            from: historical_median,
            to: latest.amount,
            delta_pct: Float.round(delta, 1)
          }
        end
    end
  end

  # |current - reference| / |reference| in percent.
  defp relative_deviation(reference, current) do
    reference = Decimal.abs(reference)

    if Decimal.equal?(reference, 0) do
      0.0
    else
      current
      |> Decimal.abs()
      |> Decimal.sub(reference)
      |> Decimal.div(reference)
      |> Decimal.mult(100)
      |> Decimal.to_float()
    end
  end

  defp status(%Date{} = last_seen, median_days, %Date{} = as_of) do
    days_since_last = Date.diff(as_of, last_seen)
    threshold = round(median_days * @cancelled_overdue_factor)

    if days_since_last > threshold, do: :cancelled, else: :active
  end

  defp median_int(numbers) do
    sorted = Enum.sort(numbers)
    n = length(sorted)

    if rem(n, 2) == 1 do
      Enum.at(sorted, div(n, 2))
    else
      [a, b] = Enum.slice(sorted, div(n, 2) - 1, 2)
      round((a + b) / 2)
    end
  end

  defp median_decimal(decimals) do
    sorted = Enum.sort(decimals, fn a, b -> Decimal.compare(a, b) != :gt end)
    n = length(sorted)

    if rem(n, 2) == 1 do
      Enum.at(sorted, div(n, 2))
    else
      [a, b] = Enum.slice(sorted, div(n, 2) - 1, 2)
      a |> Decimal.add(b) |> Decimal.div(Decimal.new(2))
    end
  end

  # Max absolute deviation from the median, expressed as a percentage of |median|.
  # When the median is zero, variance is meaningless — return 0.0 so the row
  # passes the stability gate (rare in practice; reversal bookings).
  defp variance_pct(amounts, %Decimal{} = median) do
    if Decimal.equal?(median, 0) do
      0.0
    else
      abs_median = median |> Decimal.abs() |> Decimal.to_float()

      max_dev =
        amounts
        |> Enum.map(fn a ->
          a |> Decimal.sub(median) |> Decimal.abs() |> Decimal.to_float()
        end)
        |> Enum.max()

      max_dev / abs_median * 100.0
    end
  end

  defp stability_class(variance) when variance < 2.0, do: :very_stable
  defp stability_class(variance) when variance < 10.0, do: :stable
  defp stability_class(_), do: :variable

  defp abs_monthly_float(%{monthly_equivalent: m}) do
    m |> Decimal.abs() |> Decimal.to_float()
  end
end
