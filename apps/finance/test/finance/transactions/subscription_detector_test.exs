defmodule Finance.Transactions.SubscriptionDetectorTest do
  use ExUnit.Case, async: true

  alias Finance.Transactions.SubscriptionDetector

  # Builds a minimal "transaction-like" map without touching the DB.
  defp tx(date, amount, opts \\ []) do
    %{
      booking_date: date,
      amount: Decimal.new(to_string(amount)),
      payee: Keyword.get(opts, :payee),
      payer: Keyword.get(opts, :payer),
      iban: Keyword.get(opts, :iban),
      transaction_type: Keyword.get(opts, :type)
    }
  end

  defp monthly_series(payee, start_day, amount, count) do
    Enum.map(0..(count - 1), fn i ->
      date = Date.add(start_day, i * 30)
      tx(date, amount, payee: payee)
    end)
  end

  defp monthly_series(start_day, amount, count) do
    monthly_series("Netflix", start_day, amount, count)
  end

  describe "detect/1" do
    test "empty input returns empty list" do
      assert SubscriptionDetector.detect([]) == []
    end

    test "ignores groups with too few occurrences" do
      # 2 monthly bookings = 1 interval, monthly requires 3
      txs = [
        tx(~D[2026-01-15], "-9.99", payee: "Netflix"),
        tx(~D[2026-02-15], "-9.99", payee: "Netflix")
      ]

      assert SubscriptionDetector.detect(txs) == []
    end

    test "detects a clean monthly subscription with 3 occurrences" do
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.counterparty == "Netflix"
      assert sub.cadence == :monthly
      assert sub.occurrences == 3
      assert Decimal.equal?(sub.median_amount, Decimal.new("-9.99"))
      assert sub.direction == :expense
      assert sub.stability == :very_stable
      assert sub.last_seen == ~D[2026-03-16]
      assert sub.next_expected == ~D[2026-04-15]
      assert Decimal.equal?(sub.monthly_equivalent, Decimal.new("-9.99"))
    end

    test "detects a clean biweekly subscription" do
      # Standing-order pattern: every 14 days, fixed amount
      txs = [
        tx(~D[2026-01-05], "-50.00", payee: "Sparplan"),
        tx(~D[2026-01-19], "-50.00", payee: "Sparplan"),
        tx(~D[2026-02-02], "-50.00", payee: "Sparplan"),
        tx(~D[2026-02-16], "-50.00", payee: "Sparplan")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-02-20])
      assert sub.cadence == :biweekly
      assert sub.occurrences == 4
      # 50 €/14 days → ~26 per year → ~108.33/month
      assert Decimal.equal?(sub.monthly_equivalent, Decimal.new("-108.33"))
      assert sub.stability == :very_stable
    end

    test "biweekly tolerates weekend/holiday shifts up to 17 days" do
      # Realistic SEPA pattern: a biweekly Dauerauftrag whose date hits a
      # weekend gets pushed to the next bank day. Intervals: 14, 16, 14 days.
      txs = [
        tx(~D[2026-01-05], "-25.00", payee: "Sparplan"),
        tx(~D[2026-01-19], "-25.00", payee: "Sparplan"),
        tx(~D[2026-02-04], "-25.00", payee: "Sparplan"),
        tx(~D[2026-02-18], "-25.00", payee: "Sparplan")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-02-25])
      assert sub.cadence == :biweekly
    end

    test "biweekly self-transfer (joint → personal account) groups by IBAN" do
      # Real-world Dauerauftrag pattern from the user's data: regular
      # transfer from a joint account ("Jonas Hinrichs und Lena Hinrichs")
      # to a personal account ("Jonas Hinrichs"). Both names share the user's
      # tokens, so direction-aware picking would lump every self-transfer
      # together under "Jonas Hinrichs" and destroy variance/cadence.
      # The token-overlap detector spots the self-transfer and uses the
      # destination IBAN as the discriminator.
      txs = [
        tx(~D[2026-04-20], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        ),
        tx(~D[2026-05-05], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        ),
        tx(~D[2026-05-19], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        )
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-21])
      assert sub.counterparty == "Eigenkonto · 6703"
      assert sub.cadence == :biweekly
      assert sub.direction == :expense
      assert sub.occurrences == 3
      assert sub.stability == :very_stable
      # Self-transfer subs carry the full IBAN so the UI can filter
      # transactions by it (the synthetic label doesn't match anything).
      assert sub.iban == "DE16200411110123456703"
    end

    test "regular subscriptions leave :iban as nil" do
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)
      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.iban == nil
    end

    test "two monthly self-transfers to same IBAN are detected as two monthlies, not biweekly" do
      # The user's real-world case: two monthly Daueraufträge to the same
      # account (one on day 1, one on day 15). Naive interval analysis would
      # call this biweekly (14-day gaps), giving a wrong monthly-equivalent
      # of -433.33 instead of -400.00.
      iban = "DE16200411110123456703"

      txs = [
        # Day 1 of each month — first standing order
        tx(~D[2026-01-01], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        ),
        tx(~D[2026-02-01], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        ),
        tx(~D[2026-03-01], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        ),
        # Day 15 of each month — second standing order
        tx(~D[2026-01-15], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        ),
        tx(~D[2026-02-15], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        ),
        tx(~D[2026-03-15], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: iban
        )
      ]

      subs = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      assert length(subs) == 2

      cadences = Enum.map(subs, & &1.cadence) |> Enum.uniq()
      assert cadences == [:monthly]

      counterparties = subs |> Enum.map(& &1.counterparty) |> Enum.sort()
      assert counterparties == ["Eigenkonto · 6703 · Tag 1", "Eigenkonto · 6703 · Tag 15"]

      # Each sub's monthly equivalent is -200, total -400 across both
      monthly_floats = Enum.map(subs, &Decimal.to_float(&1.monthly_equivalent))
      assert Enum.all?(monthly_floats, &(&1 == -200.0))
    end

    test "split filters out non-Dauerauftrag transactions before clustering" do
      # User mentioned: "Es gehen auch Transaktionen an diese IBAN, die
      # nicht zu einem Dauerauftrag gehören." The MAD-based outlier filter
      # must clean those out BEFORE the alternating-split runs, otherwise
      # `same_amount?` rejects the split and we fall back to biweekly.
      iban = "DE16200411110123456703"

      shared = [
        payer: "Jonas Hinrichs und Lena Hinrichs",
        payee: "Jonas Hinrichs",
        iban: iban
      ]

      txs = [
        tx(~D[2026-01-01], "-200.00", shared),
        tx(~D[2026-01-15], "-200.00", shared),
        # One-off transactions of different amounts — should be filtered out
        tx(~D[2026-01-20], "-50.00", shared),
        tx(~D[2026-02-01], "-200.00", shared),
        tx(~D[2026-02-15], "-200.00", shared),
        tx(~D[2026-02-20], "-500.00", shared),
        tx(~D[2026-03-01], "-200.00", shared),
        tx(~D[2026-03-15], "-200.00", shared)
      ]

      subs = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      assert length(subs) == 2
      assert Enum.all?(subs, &(&1.cadence == :monthly))
      assert Enum.all?(subs, &Decimal.equal?(&1.median_amount, Decimal.new("-200.00")))
    end

    test "real biweekly (day-of-month drifts) is NOT split into two monthlies" do
      # Sparplan every 14 days: the day-of-month wanders through the month.
      # Regression guard so the split heuristic doesn't over-fire.
      iban = "DE16200411110123456703"

      shared = [
        payer: "Jonas Hinrichs und Lena Hinrichs",
        payee: "Jonas Hinrichs",
        iban: iban
      ]

      txs = [
        tx(~D[2026-01-01], "-50.00", shared),
        tx(~D[2026-01-15], "-50.00", shared),
        tx(~D[2026-01-29], "-50.00", shared),
        tx(~D[2026-02-12], "-50.00", shared),
        tx(~D[2026-02-26], "-50.00", shared),
        tx(~D[2026-03-12], "-50.00", shared)
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-03-20])
      assert sub.cadence == :biweekly
      assert sub.counterparty == "Eigenkonto · 6703"
    end

    test "different self-transfers (different IBANs) form separate subscriptions" do
      # Two distinct standing orders from the joint account to two different
      # personal accounts — they must NOT merge into one bucket.
      txs = [
        # Standing order #1 → savings account (200 € biweekly)
        tx(~D[2026-04-20], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        ),
        tx(~D[2026-05-05], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        ),
        tx(~D[2026-05-19], "-200.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE16200411110123456703"
        ),
        # Standing order #2 → brokerage (50 € biweekly)
        tx(~D[2026-04-20], "-50.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE89370400440532013000"
        ),
        tx(~D[2026-05-05], "-50.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE89370400440532013000"
        ),
        tx(~D[2026-05-19], "-50.00",
          payer: "Jonas Hinrichs und Lena Hinrichs",
          payee: "Jonas Hinrichs",
          iban: "DE89370400440532013000"
        )
      ]

      subs = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-21])
      counterparties = subs |> Enum.map(& &1.counterparty) |> Enum.sort()
      assert counterparties == ["Eigenkonto · 3000", "Eigenkonto · 6703"]
    end

    test "in- and outgoing self-transfers on the same IBAN stay separate" do
      # Real case: a -200 € "Nebenkosten" standing order to an own account
      # that also receives +2.700 € Umbuchungen every month. Keyed on the
      # IBAN alone both directions merged, the group median landed between
      # -200 and +2.700, and neither series survived the variance check.
      iban = "DE80120300001234567066"

      out_txs =
        Enum.map(0..5, fn i ->
          tx(Date.add(~D[2026-01-03], i * 30), "-200.00",
            payer: "Jonas Hinrichs und Lena Hinrichs",
            payee: "HERR JONAS HINRICHS",
            iban: iban
          )
        end)

      in_txs =
        Enum.map(0..5, fn i ->
          tx(Date.add(~D[2026-01-12], i * 30), "2700.00",
            payer: "Jonas Hinrichs",
            payee: "Jonas Hinrichs",
            iban: iban
          )
        end)

      subs = SubscriptionDetector.detect(out_txs ++ in_txs, as_of: ~D[2026-06-20])

      assert [expense, income] = Enum.sort_by(subs, & &1.direction)
      assert expense.counterparty == "Eigenkonto · 7066"
      assert expense.cadence == :monthly
      assert Decimal.equal?(expense.median_amount, Decimal.new("-200.00"))
      assert income.counterparty == "Eigenkonto · 7066 · Eingang"
      assert income.cadence == :monthly
      assert Decimal.equal?(income.median_amount, Decimal.new("2700.00"))
    end

    test "spouse transfer (only shared surname) is NOT treated as self-transfer" do
      # One shared name token (e.g. married couple) must not collapse into
      # the self-transfer bucket — that's a regular interpersonal pattern.
      txs = [
        tx(~D[2026-01-25], "-100.00",
          payer: "Jonas Hinrichs",
          payee: "Lena Hinrichs",
          iban: "DE89370400440532013000"
        ),
        tx(~D[2026-02-25], "-100.00",
          payer: "Jonas Hinrichs",
          payee: "Lena Hinrichs",
          iban: "DE89370400440532013000"
        ),
        tx(~D[2026-03-25], "-100.00",
          payer: "Jonas Hinrichs",
          payee: "Lena Hinrichs",
          iban: "DE89370400440532013000"
        )
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      assert sub.counterparty == "Lena Hinrichs"
    end

    test "biweekly is distinct from monthly — 30-day intervals do not match" do
      # Regression guard: the biweekly range (12..17) must not overlap
      # monthly (27..33). A monthly sub must still classify as monthly.
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.cadence == :monthly
    end

    test "detects an annual subscription with just 2 occurrences" do
      txs = [
        tx(~D[2024-05-20], "-150.00", payee: "ADAC"),
        tx(~D[2025-05-22], "-150.00", payee: "ADAC")
      ]

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.cadence == :annual
      assert sub.occurrences == 2
      # 150 € yearly → 12.50 € / Monat
      assert Decimal.equal?(sub.monthly_equivalent, Decimal.new("-12.50"))
    end

    test "detects a quarterly subscription (GEZ pattern)" do
      txs = [
        tx(~D[2025-08-01], "-55.08", payee: "GEZ"),
        tx(~D[2025-11-01], "-55.08", payee: "GEZ"),
        tx(~D[2026-02-01], "-55.08", payee: "GEZ"),
        tx(~D[2026-05-01], "-55.08", payee: "GEZ")
      ]

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.cadence == :quarterly
      assert sub.occurrences == 4
      # 55.08 €/Quartal → 18.36 €/Monat
      assert Decimal.equal?(sub.monthly_equivalent, Decimal.new("-18.36"))
    end

    test "income subscriptions (positive amount) are detected as :income" do
      txs = monthly_series("Arbeitgeber GmbH", ~D[2025-12-30], "2500.00", 5)

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.direction == :income
      assert sub.cadence == :monthly
      assert Decimal.equal?(sub.monthly_equivalent, Decimal.new("2500.00"))
    end

    test "falls back to payer when payee is nil" do
      txs = [
        tx(~D[2026-01-15], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-02-14], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-03-16], "2500.00", payer: "ACME GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.counterparty == "ACME GmbH"
    end

    test "skips rows where both payee and payer are nil" do
      txs = [
        tx(~D[2026-01-15], "-10.00"),
        tx(~D[2026-02-14], "-10.00"),
        tx(~D[2026-03-16], "-10.00")
      ]

      assert SubscriptionDetector.detect(txs) == []
    end

    test "skips rows with missing booking_date or amount" do
      txs = [
        %{booking_date: nil, amount: Decimal.new("-10.00"), payee: "X", payer: nil},
        %{booking_date: ~D[2026-01-15], amount: nil, payee: "X", payer: nil}
      ]

      assert SubscriptionDetector.detect(txs) == []
    end

    test "irregular intervals → not a subscription (median falls outside any cadence)" do
      # Diffs: 20, 20, 20 → median 20, falls into the gap between
      # biweekly (12..17) and monthly (27..33).
      txs = [
        tx(~D[2026-01-01], "-10.00", payee: "Random"),
        tx(~D[2026-01-21], "-10.00", payee: "Random"),
        tx(~D[2026-02-10], "-10.00", payee: "Random"),
        tx(~D[2026-03-02], "-10.00", payee: "Random")
      ]

      assert SubscriptionDetector.detect(txs) == []
    end

    test "tolerates a single outlier interval — median absorbs it" do
      # Diffs: 30, 47, 30 → median 30 (monthly). One missed/delayed payment
      # should not break detection.
      txs = [
        tx(~D[2026-01-01], "-10.00", payee: "Strom"),
        tx(~D[2026-01-31], "-10.00", payee: "Strom"),
        tx(~D[2026-03-19], "-10.00", payee: "Strom"),
        tx(~D[2026-04-18], "-10.00", payee: "Strom")
      ]

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.cadence == :monthly
    end

    test "high amount variance rejects the candidate (> 25%)" do
      txs = [
        tx(~D[2026-01-15], "-10.00", payee: "Amazon"),
        tx(~D[2026-02-14], "-50.00", payee: "Amazon"),
        tx(~D[2026-03-16], "-100.00", payee: "Amazon")
      ]

      assert SubscriptionDetector.detect(txs) == []
    end

    test "moderate variance (< 25%) is accepted and marked :stable" do
      # ±8% — Strom-Abschlag-typisch
      txs = [
        tx(~D[2026-01-15], "-85.00", payee: "Stadtwerke"),
        tx(~D[2026-02-14], "-92.00", payee: "Stadtwerke"),
        tx(~D[2026-03-16], "-88.00", payee: "Stadtwerke")
      ]

      assert [sub] = SubscriptionDetector.detect(txs)
      assert sub.stability == :stable
      assert sub.amount_variance_pct > 2.0 and sub.amount_variance_pct < 10.0
    end

    test "results sorted by absolute monthly impact descending" do
      # Mix of income and expense subs of different sizes
      netflix = monthly_series("Netflix", ~D[2026-01-15], "-9.99", 3)
      employer = monthly_series("Arbeitgeber", ~D[2026-01-15], "2500.00", 3)

      gez = [
        tx(~D[2025-08-01], "-55.08", payee: "GEZ"),
        tx(~D[2025-11-01], "-55.08", payee: "GEZ"),
        tx(~D[2026-02-01], "-55.08", payee: "GEZ")
      ]

      result = SubscriptionDetector.detect(netflix ++ employer ++ gez)
      counterparties = Enum.map(result, & &1.counterparty)

      # Arbeitgeber 2500 > GEZ 18.36 > Netflix 9.99
      assert counterparties == ["Arbeitgeber", "GEZ", "Netflix"]
    end

    test "next_expected = last_seen + median interval" do
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)

      [sub] = SubscriptionDetector.detect(txs)
      assert Date.diff(sub.next_expected, sub.last_seen) in 28..32
    end
  end

  # A salary is the hardest recurring series this app sees: the date moves
  # because banks pull payment forward off weekends and holidays, and the
  # amount moves because overtime and allowances do. Both mechanisms are
  # covered individually above; these lock in the *combination*, which is what
  # a real payslip produces.
  describe "own accounts by IBAN" do
    # Real shape: DKB leaves the payer empty, so the name check cannot see a
    # self-transfer. Monthly -300 to the own Trade Republic account drowned in
    # a group with every other transfer to the user's name.
    defp own_account_mix do
      to_own =
        for {date, i} <-
              Enum.with_index([~D[2026-09-03], ~D[2026-10-01], ~D[2026-11-02], ~D[2026-12-01]]) do
          tx(date, "-300.00",
            payee: "Jonas Hinrichs",
            iban: "DE52100123450123456702",
            type: if(i == 0, do: "ECHTZEIT-UEBERWEISUNG", else: "DAUERAUFTRAG")
          )
        end

      noise =
        for {date, amount} <- [
              {~D[2026-09-10], "-5000.00"},
              {~D[2026-09-25], "-100.00"},
              {~D[2026-10-12], "-1800.00"},
              {~D[2026-10-20], "-250.00"},
              {~D[2026-11-14], "-1100.00"},
              {~D[2026-11-28], "-40.00"}
            ] do
          tx(date, amount, payee: "Jonas Hinrichs", iban: "LU584080000050017037")
        end

      to_own ++ noise
    end

    test "without own IBANs the series is lost among other transfers to the same name" do
      assert SubscriptionDetector.detect(own_account_mix(), as_of: ~D[2026-12-16]) == []
    end

    test "a booking to an own IBAN counts as a self-transfer" do
      assert [sub] =
               SubscriptionDetector.detect(own_account_mix(),
                 as_of: ~D[2026-12-16],
                 own_ibans: ["DE52 1001 2345 0123 4567 02"]
               )

      assert sub.counterparty == "Eigenkonto · 6702"
      assert sub.cadence == :monthly
      assert sub.occurrences == 4
      assert sub.status == :active
      assert Decimal.equal?(sub.median_amount, "-300.00")
    end
  end

  describe "German salary shape" do
    # Salary due on the 1st, pulled to the previous banking day when the 1st
    # falls on a weekend or a German public holiday. Real 2026 calendar:
    # 01.01. Neujahr, 01.02./01.03./01.11. Sonntag, 01.05. Maifeiertag,
    # 01.08. Samstag. Day-diffs come out as 30, 28, 33, 29, 32, 30, 30, 32,
    # 30, 29, 32 — all inside `monthly`'s 27..33, and the median is 30.
    @salary_dates [
      ~D[2025-12-31],
      ~D[2026-01-30],
      ~D[2026-02-27],
      ~D[2026-04-01],
      ~D[2026-04-30],
      ~D[2026-06-01],
      ~D[2026-07-01],
      ~D[2026-07-31],
      ~D[2026-09-01],
      ~D[2026-10-01],
      ~D[2026-10-30],
      ~D[2026-12-01]
    ]

    defp salary_series(amounts) do
      @salary_dates
      |> Enum.zip(amounts)
      |> Enum.map(fn {date, amount} ->
        tx(date, amount, payer: "Arbeitgeber GmbH", payee: "Jonas Hinrichs")
      end)
    end

    test "banking-calendar shifts over a full year still read as monthly" do
      txs = salary_series(List.duplicate("3000.00", 12))

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-15])
      assert sub.counterparty == "Arbeitgeber GmbH"
      assert sub.cadence == :monthly
      assert sub.direction == :income
      assert sub.status == :active
      assert sub.occurrences == 12
    end

    test "an amount swinging ±100 € around 3.000 € stays well inside the variance gate" do
      # Continuously varying, the way overtime and allowances actually move —
      # not a flat amount with a few spikes.
      txs =
        salary_series([
          "3012.40",
          "2948.10",
          "3087.55",
          "2961.20",
          "3103.90",
          "2935.60",
          "3041.75",
          "2914.30",
          "3096.15",
          "2972.80",
          "3058.45",
          "2925.90"
        ])

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-15])
      assert sub.cadence == :monthly
      assert sub.occurrences == 12, "no month may be dropped as an amount outlier"
      # Max deviation / median — nowhere near the 25 % rejection threshold.
      assert sub.amount_variance_pct < 5.0
      assert sub.stability == :stable
    end

    test "a flat amount with occasional ±100 € months is not thinned out either" do
      # The other realistic shape: mostly identical, a few months off. Worth
      # its own case because it drives the outlier filter's MAD to ~0, where
      # the percentage fallback (30 % of median) takes over — and 100 € on
      # 3.000 € is nowhere near it.
      txs =
        salary_series([
          "3000",
          "2950",
          "3100",
          "3000",
          "2900",
          "3050",
          "3000",
          "3100",
          "2900",
          "3000",
          "2980",
          "3000"
        ])

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-15])
      assert sub.occurrences == 12
      assert Decimal.equal?(sub.median_amount, Decimal.new("3000"))
      assert sub.stability == :stable
    end

    test "Weihnachtsgeld mid-series is filtered without disturbing the rhythm" do
      txs =
        salary_series([
          "3012.40",
          "2948.10",
          "3087.55",
          "2961.20",
          "3103.90",
          "2935.60",
          "3041.75",
          "2914.30",
          "3096.15",
          # November: double payment
          "6100.00",
          "3058.45",
          "2925.90"
        ])

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-15])
      assert sub.cadence == :monthly
      assert sub.occurrences == 11, "the bonus month is dropped from the series"
      # Median over the regular months only — the bonus doesn't inflate it.
      assert Decimal.lt?(sub.median_amount, Decimal.new("3100"))
      # The December payment is untouched, so the projection stays current.
      assert sub.last_seen == ~D[2026-12-01]
    end

    test "individual intervals outside 27..33 are absorbed by the median" do
      # 25 and 35 days both fall outside the monthly window; the median of
      # [31, 25, 35, 29, 31] is 31, and only the median is gated.
      txs = [
        tx(~D[2026-01-01], "3000", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-02-01], "2950", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-02-26], "3050", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-04-02], "3000", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-05-01], "2980", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-06-01], "3020", payer: "Arbeitgeber GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-06-15])
      assert sub.cadence == :monthly
      assert sub.occurrences == 6
    end

    # A cent-tight salary plus a small raise. MAD lands around 1.35 here, so
    # before the `@outlier_min_pct` floor the newest payment sat 9 MADs out and
    # was discarded as a bonus — the series kept running but `last_seen` stayed
    # a month behind, which reads as "the new payment wasn't recognized".
    defp tight_salary_series(latest_amount) do
      [
        tx(~D[2025-12-30], "2998.40", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-01-29], "3001.10", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-02-27], "2999.55", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-03-31], "3000.20", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-04-29], "2997.90", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-05-28], latest_amount, payer: "Arbeitgeber GmbH")
      ]
    end

    test "a €12 raise on a cent-tight salary keeps the newest payment in the series" do
      txs = tight_salary_series("3012.00")

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-06-05])
      assert sub.occurrences == 6
      assert sub.last_seen == ~D[2026-05-28]
      assert sub.next_expected == ~D[2026-06-26]
      assert sub.status == :active
    end

    test "the outlier filter is bounded by a share of the median, not only by MAD" do
      # Every one of these is a plausible raise or payroll correction on a
      # €3.000 salary — up to 6.7%. None may be mistaken for a bonus, however
      # tight the preceding months were.
      for extra <- ["2.00", "8.00", "12.00", "50.00", "200.00"] do
        amount = Decimal.add(Decimal.new("3000.00"), Decimal.new(extra))
        txs = tight_salary_series(Decimal.to_string(amount))

        assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-06-05])
        assert sub.last_seen == ~D[2026-05-28], "+#{extra} € was dropped as an outlier"
        assert sub.occurrences == 6
      end
    end

    test "a genuine Weihnachtsgeld on the same cent-tight series is still filtered" do
      # The other side of the floor: double pay is ~100% off the median, far
      # past 30%, so the filter still does the job it exists for.
      txs = tight_salary_series("6000.00")

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-06-05])
      assert sub.occurrences == 5
      assert sub.last_seen == ~D[2026-04-29]
    end

    test "two payments alone are not enough for a monthly series" do
      # The other way "not recognized" can present: `monthly` demands 3
      # occurrences, so a history that starts with the April payment yields
      # nothing at all — regardless of amounts.
      txs = [
        tx(~D[2026-04-29], "3000.00", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-05-28], "3012.00", payer: "Arbeitgeber GmbH")
      ]

      assert SubscriptionDetector.detect(txs, as_of: ~D[2026-06-05]) == []
    end

    test "case and whitespace variants of the employer form one series" do
      # Real payroll history: the bank rewrote the sender three ways across
      # consecutive months. Grouped by the raw string this split into three
      # series — the biggest looked cancelled because it ended in April, and
      # neither of the others had a pattern left.
      txs = [
        tx(~D[2026-01-29], "2443.51", payer: "INNOQ DEUTSCHLAND GMBH"),
        tx(~D[2026-02-27], "2456.51", payer: "INNOQ DEUTSCHLAND GMBH"),
        tx(~D[2026-03-26], "2456.51", payer: "INNOQ DEUTSCHLAND GMBH"),
        tx(~D[2026-04-29], "2443.51", payer: "INNOQ DEUTSCHLAND  GMBH"),
        tx(~D[2026-05-28], "2455.01", payer: "innoQ Deutschland GmbH"),
        tx(~D[2026-06-29], "2443.51", payer: "innoQ Deutschland GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-06-29])
      assert sub.cadence == :monthly
      assert sub.occurrences == 6
      assert sub.status == :active
      assert sub.last_seen == ~D[2026-06-29]
      # Labelled with the spelling the bank uses now, not the oldest one.
      assert sub.counterparty == "innoQ Deutschland GmbH"
    end

    test "folding case does not merge genuinely different counterparties" do
      txs =
        Enum.flat_map(0..2, fn i ->
          [
            tx(Date.add(~D[2026-01-05], i * 30), "-40.00", payee: "Stadtwerke Köln"),
            tx(Date.add(~D[2026-01-12], i * 30), "-40.00", payee: "Stadtwerke Bonn")
          ]
        end)

      labels =
        txs
        |> SubscriptionDetector.detect(as_of: ~D[2026-03-15])
        |> Enum.map(& &1.counterparty)
        |> Enum.sort()

      assert labels == ["Stadtwerke Bonn", "Stadtwerke Köln"]
    end

    test "a direct debit stays one series when the creditor's name changes" do
      # Real case: the bank switched the creditor's name mid-series. Grouped by
      # name, the old spelling looked cancelled and the new one had only two
      # bookings — the subscription vanished. The creditor's IBAN never changed.
      iban = "DE69362500000300094643"
      old = "SWB Service-, Wohnungsvermietungs- und ."
      new = "SWB-Service- Wohnungsvermietungs- und -baugesellschaft mbH"

      txs = [
        tx(~D[2026-08-05], "-33.32", payee: old, iban: iban, type: "FOLGELASTSCHRIFT"),
        tx(~D[2026-09-03], "-33.32", payee: old, iban: iban, type: "FOLGELASTSCHRIFT"),
        tx(~D[2026-10-05], "-33.32", payee: old, iban: iban, type: "FOLGELASTSCHRIFT"),
        tx(~D[2026-11-05], "-33.32", payee: new, iban: iban, type: "FOLGELASTSCHRIFT"),
        tx(~D[2026-12-03], "-33.32", payee: new, iban: iban, type: "FOLGELASTSCHRIFT")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-15])
      assert sub.cadence == :monthly
      assert sub.occurrences == 5
      assert sub.status == :active
      assert sub.counterparty == new

      assert Enum.sort(sub.grouping_keys) ==
               Enum.sort([String.downcase(old), String.downcase(new)])
    end

    test "card payments sharing an acquirer IBAN are not merged" do
      # Card and ELV payments carry the payment processor's IBAN, which real
      # data shares across many unrelated merchants.
      acquirer = "DE96120300000000000904"

      txs =
        Enum.flat_map(0..2, fn i ->
          [
            tx(Date.add(~D[2026-01-05], i * 30), "-12.99",
              payee: "Streaming Dienst",
              iban: acquirer,
              type: "KARTENZAHLUNG"
            ),
            tx(Date.add(~D[2026-01-09], i * 9), "-57.30",
              payee: "Supermarkt",
              iban: acquirer,
              type: "SEPA-ELV-LASTSCHRIFT"
            )
          ]
        end)

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-03-15])
      assert sub.counterparty == "Streaming Dienst"
      assert sub.occurrences == 3
    end

    test "a special payment as the LATEST booking sets last_seen back one period" do
      # Documents a real limitation rather than desired behaviour: `build/6`
      # runs over the *filtered* series, so when the newest booking is the one
      # dropped as an outlier, `last_seen` and `next_expected` refer to the
      # month before. The series stays detected and `:active`, but the
      # projected date is one period stale — which is why
      # `Finance.Liquidity.Forecast` treats an already-passed due date as
      # `overdue` instead of dropping it.
      txs = [
        tx(~D[2026-07-01], "3012.40", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-08-03], "2948.10", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-09-01], "3087.55", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-10-01], "2961.20", payer: "Arbeitgeber GmbH"),
        tx(~D[2026-11-02], "3103.90", payer: "Arbeitgeber GmbH"),
        # December: salary and Weihnachtsgeld in one booking
        tx(~D[2026-12-01], "6100.00", payer: "Arbeitgeber GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-12-10])
      assert sub.cadence == :monthly
      assert sub.occurrences == 5
      assert sub.last_seen == ~D[2026-11-02]
      assert sub.status == :active
      # Already in the past at `as_of` — the December payment did arrive, we
      # just filtered the booking that proves it.
      assert Date.before?(sub.next_expected, ~D[2026-12-10])
    end
  end

  describe "status" do
    test ":active when last booking is within the cadence window" do
      # Monthly sub, last booking 15 days ago — well within 30-day window
      today = ~D[2026-05-20]
      txs = monthly_series(~D[2026-03-06], "-9.99", 3)

      [sub] = SubscriptionDetector.detect(txs, as_of: today)
      assert sub.status == :active
    end

    test ":cancelled when last booking is older than 1.5× the median interval" do
      # Monthly sub. Threshold = 30 * 1.5 = 45 days.
      # last_seen = 2026-03-01, today = 2026-05-20 → 80 days since last → cancelled
      today = ~D[2026-05-20]

      txs = [
        tx(~D[2026-01-01], "-9.99", payee: "Netflix"),
        tx(~D[2026-01-31], "-9.99", payee: "Netflix"),
        tx(~D[2026-03-01], "-9.99", payee: "Netflix")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: today)
      assert sub.status == :cancelled
    end

    test ":active right at the threshold (≤ 1.5× median)" do
      # Threshold for monthly = 45 days. 45 = active, 46 = cancelled.
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)
      # Last booking = 2026-03-16. +45 days = 2026-04-30 → still active.
      today_at_threshold = Date.add(~D[2026-03-16], 45)

      [sub] = SubscriptionDetector.detect(txs, as_of: today_at_threshold)
      assert sub.status == :active

      [sub] = SubscriptionDetector.detect(txs, as_of: Date.add(today_at_threshold, 1))
      assert sub.status == :cancelled
    end

    test "annual subscription stays :active for nearly 1.5 years" do
      # Threshold for annual = 365 * 1.5 = 548 days.
      # 2024-05-15 → 2025-05-15 = 365 days (annual-classified, range 350..380).
      # 2025-05-15 → 2026-05-20 = 370 days since last → 370 < 548 → active.
      today = ~D[2026-05-20]

      txs = [
        tx(~D[2024-05-15], "-150.00", payee: "ADAC"),
        tx(~D[2025-05-15], "-150.00", payee: "ADAC")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: today)
      assert sub.cadence == :annual
      assert sub.status == :active
    end

    test "annual subscription is :cancelled after ~2 years without renewal" do
      today = ~D[2026-05-20]

      txs = [
        tx(~D[2023-03-15], "-150.00", payee: "ADAC"),
        # last seen 2 years ago — past annual threshold
        tx(~D[2024-03-15], "-150.00", payee: "ADAC")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: today)
      assert sub.cadence == :annual
      assert sub.status == :cancelled
    end

    test "exposes a price-anomaly when the latest booking deviates >10% from historical median" do
      # 4 monthly bookings: 10, 10, 10, then 12 (latest +20%). Variance over
      # the whole set is ~20% — still within the 25% subscription threshold,
      # so this remains a valid (but `:variable`) subscription AND triggers a
      # price-anomaly.
      txs = [
        tx(~D[2026-01-15], "-10.00", payee: "Netflix"),
        tx(~D[2026-02-14], "-10.00", payee: "Netflix"),
        tx(~D[2026-03-16], "-10.00", payee: "Netflix"),
        tx(~D[2026-04-15], "-12.00", payee: "Netflix")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-20])
      assert %{price_anomaly: %{from: from, to: to, delta_pct: delta}} = sub
      assert Decimal.equal?(from, Decimal.new("-10.00"))
      assert Decimal.equal?(to, Decimal.new("-12.00"))
      assert delta > 15 and delta < 25
    end

    test "stable amounts → no price-anomaly" do
      txs = monthly_series("Netflix", ~D[2026-01-15], "-9.99", 4)

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-20])
      assert sub.price_anomaly == nil
    end

    test "a persistent raise that was filtered as an outlier is still reported" do
      # 100 → 200 is beyond the 30 % outlier floor, so the old amount stays
      # the subscription's median. The two bookings at the new level prove
      # it's a price change, not a one-off.
      txs = [
        tx(~D[2026-01-15], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-02-14], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-03-16], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-04-15], "-200.00", payee: "Stadtwerke"),
        tx(~D[2026-05-15], "-200.00", payee: "Stadtwerke")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-20])
      assert %{from: from, to: to, delta_pct: delta} = sub.price_anomaly
      assert Decimal.equal?(from, Decimal.new("-100.00"))
      assert Decimal.equal?(to, Decimal.new("-200.00"))
      assert delta == 100.0
    end

    test "a one-off bonus on the latest booking is not a price change" do
      txs = [
        tx(~D[2026-01-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-04-25], "5000.00", payer: "ACME GmbH")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-01])
      assert sub.price_anomaly == nil
    end

    test "a latest booking far below the previous one does not confirm a new level" do
      # 300 is a one-off, 150 is half of it: the last two bookings disagree,
      # so neither is a persistent new level.
      txs = [
        tx(~D[2026-01-15], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-02-14], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-03-16], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-04-15], "-300.00", payee: "Stadtwerke"),
        tx(~D[2026-05-15], "-150.00", payee: "Stadtwerke")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-20])
      assert sub.price_anomaly == nil
    end

    test "a persistent price drop that was filtered as an outlier is reported as a drop" do
      txs = [
        tx(~D[2026-01-15], "-100.00", payee: "Netflix"),
        tx(~D[2026-02-14], "-100.00", payee: "Netflix"),
        tx(~D[2026-03-16], "-100.00", payee: "Netflix"),
        tx(~D[2026-04-15], "-50.00", payee: "Netflix"),
        tx(~D[2026-05-15], "-50.00", payee: "Netflix")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-20])
      assert %{from: from, to: to, delta_pct: -50.0} = sub.price_anomaly
      assert Decimal.equal?(from, Decimal.new("-100.00"))
      assert Decimal.equal?(to, Decimal.new("-50.00"))
      assert sub.last_seen == ~D[2026-05-15]
    end

    test "small drift (<10%) → no price-anomaly" do
      txs = [
        tx(~D[2026-01-15], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-02-14], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-03-16], "-105.00", payee: "Stadtwerke")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-03-20])
      assert sub.price_anomaly == nil
    end

    test "salary with small drift + one bonus month → bonus filtered as outlier" do
      # Real-world data shape: 2 regular salaries, 1 with a minor adjustment
      # (€13 — Sozialversicherungs-Rundung), 1 with a meaningful bonus.
      # The MAD-based filter catches the bonus because the other 3 deviations
      # are tiny (≤6.5), making the bonus's deviation hundreds of MADs away.
      txs = [
        tx(~D[2026-01-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2513.00", payer: "ACME GmbH"),
        tx(~D[2026-04-25], "4000.00", payer: "ACME GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-01])
      assert sub.counterparty == "ACME GmbH"
      assert sub.cadence == :monthly
      # Bonus filtered → median over the 3 regular salaries
      assert sub.occurrences == 3
    end

    test "bonus REPLACES a regular monthly payment on its normal slot (AMQ shape)" do
      # Exact data shape from the real user bug report: 4 monthly salaries
      # from the same employer, but month 2's payment carries a sizeable
      # bonus on top — the bank booked salary+bonus together, no separate
      # bonus row. After amount-outlier filtering, the remaining 3 dates
      # have a 60-day gap (Jan → Mar → Apr), so cadence-over-filtered fails.
      # The robust cadence detector must fall back to all-dates to find
      # the monthly rhythm.
      txs = [
        tx(~D[2026-01-29], "2500.51", payer: "AMQ DEUTSCHLAND GMBH"),
        # Salary + bonus baked into a single booking on the regular monthly slot
        tx(~D[2026-02-27], "6000.09", payer: "AMQ DEUTSCHLAND GMBH"),
        tx(~D[2026-03-26], "2513.51", payer: "AMQ DEUTSCHLAND GMBH"),
        tx(~D[2026-04-29], "2500.51", payer: "AMQ DEUTSCHLAND GMBH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-20])
      assert sub.counterparty == "AMQ DEUTSCHLAND GMBH"
      assert sub.cadence == :monthly
      assert sub.direction == :income
      # Bonus filtered out → median sits on the regular ~2500 salary
      assert Decimal.equal?(sub.median_amount, Decimal.new("2500.51"))
      assert sub.stability == :very_stable
    end

    test "moderate bonus (1.5× regular salary) is still caught by MAD filter" do
      # Common Urlaubsgeld / 13th-month pattern. With the old simple
      # multiplicative bounds [0.5, 2.0] this slipped through (1.5 < 2.0)
      # and the variance check killed detection. MAD catches it because
      # the regulars are nearly identical.
      txs = [
        tx(~D[2026-01-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-04-25], "3750.00", payer: "ACME GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-01])
      assert sub.cadence == :monthly
      assert sub.occurrences == 3
      assert Decimal.equal?(sub.median_amount, Decimal.new("2500.00"))
    end

    test "salary + separate bonus row → still detected as monthly (outlier filter)" do
      # The user's real-world bug report: regular salary + one bonus row from
      # the same employer kills variance check without outlier filtering.
      txs = [
        tx(~D[2026-01-25], "2500.00", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payer: "ACME GmbH"),
        # Small bonus payment from the same employer between regular paychecks
        tx(~D[2026-03-15], "200.00", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2500.00", payer: "ACME GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      assert sub.counterparty == "ACME GmbH"
      assert sub.cadence == :monthly
      assert sub.direction == :income
      assert Decimal.equal?(sub.median_amount, Decimal.new("2500.00"))
      # The bonus row is filtered out → occurrences reflects only the salaries
      assert sub.occurrences == 3
      assert sub.stability == :very_stable
    end

    test "monthly Stadtwerke + one large Jahresabrechnung → detected (outlier filter)" do
      # 100 €/month Abschlag, plus one 500 € Jahresabrechnung. Without the
      # outlier filter, variance ≈ 400 % → rejected.
      txs = [
        tx(~D[2026-01-05], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-02-05], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-03-05], "-100.00", payee: "Stadtwerke"),
        tx(~D[2026-04-05], "-500.00", payee: "Stadtwerke"),
        tx(~D[2026-05-05], "-100.00", payee: "Stadtwerke")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-20])
      assert sub.cadence == :monthly
      assert Decimal.equal?(sub.median_amount, Decimal.new("-100.00"))
      assert sub.occurrences == 4
      assert sub.stability == :very_stable
    end

    test "outlier filter does NOT touch already-stable amounts (regression)" do
      # All amounts within ±20 % of median → no outliers; behavior identical
      # to before the filter was added.
      txs = [
        tx(~D[2026-01-25], "-85.00", payee: "Stadtwerke"),
        tx(~D[2026-02-25], "-92.00", payee: "Stadtwerke"),
        tx(~D[2026-03-25], "-88.00", payee: "Stadtwerke")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      assert sub.occurrences == 3
      assert sub.stability == :stable
    end

    test "too-aggressive filtering: 2 of 3 are outliers → not enough left, no detection" do
      # Three transactions with vastly different amounts. Median = middle one.
      # The other two are both >2× and <0.5× → filtered out.
      # 1 remaining → below all min-occurrences thresholds → not detected.
      # (Better outcome than the old code which would have rejected on variance.)
      txs = [
        tx(~D[2026-01-15], "-10.00", payee: "Random"),
        tx(~D[2026-02-15], "-100.00", payee: "Random"),
        tx(~D[2026-03-15], "-1000.00", payee: "Random")
      ]

      assert SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01]) == []
    end

    test "DKB salary shape: payer=employer, payee=user → groups under employer (not user)" do
      # This is the real-world DKB data shape: both fields populated for
      # incoming payments. Previously the detector picked `payee` (the
      # user's own name), so every incoming payment bucketed together
      # — salary + refunds + gifts → variance destroyed. The fix uses
      # the amount sign to pick the "other party": payer for income,
      # payee for expenses.
      txs = [
        tx(~D[2026-01-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2700.00", payee: "Hans Müller", payer: "ACME GmbH"),
        tx(~D[2026-04-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH")
      ]

      assert [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2026-05-01])
      assert sub.counterparty == "ACME GmbH"
      assert sub.cadence == :monthly
      assert sub.direction == :income
      assert Decimal.equal?(sub.median_amount, Decimal.new("2500.00"))
    end

    test "mixed incoming + outgoing under the same field-shape stay separated" do
      # Salary FROM employer (income) and Stadtwerke TO you (expense).
      # If both ended up in the same counterparty bucket, neither would
      # be detected as a recurring pattern. Direction-aware picking
      # ensures `payer` for salary and `payee` for Stadtwerke.
      txs = [
        # Salary
        tx(~D[2026-01-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH"),
        tx(~D[2026-02-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH"),
        tx(~D[2026-03-25], "2500.00", payee: "Hans Müller", payer: "ACME GmbH"),
        # Strom
        tx(~D[2026-01-05], "-85.00", payee: "Stadtwerke", payer: "Hans Müller"),
        tx(~D[2026-02-05], "-85.00", payee: "Stadtwerke", payer: "Hans Müller"),
        tx(~D[2026-03-05], "-85.00", payee: "Stadtwerke", payer: "Hans Müller")
      ]

      subs = SubscriptionDetector.detect(txs, as_of: ~D[2026-04-01])
      counterparties = Enum.map(subs, & &1.counterparty) |> Enum.sort()
      assert counterparties == ["ACME GmbH", "Stadtwerke"]
    end

    test "small dataset (< 3 transactions) skips the outlier filter entirely" do
      # With only 2 transactions, "median outlier" is meaningless.
      # An annual subscription qualifies with 2 entries; we should not
      # accidentally drop one of them just because amounts differ slightly.
      txs = [
        tx(~D[2024-05-15], "-150.00", payee: "ADAC"),
        tx(~D[2025-05-15], "-180.00", payee: "ADAC")
      ]

      [sub] = SubscriptionDetector.detect(txs, as_of: ~D[2025-06-01])
      assert sub.cadence == :annual
      assert sub.occurrences == 2
    end

    test "as_of defaults to Date.utc_today/0 when not provided" do
      # Just verify the option is wired through — we can't assert on the
      # exact status without knowing today, but we can confirm the function
      # accepts the no-arg call shape.
      txs = monthly_series(~D[2026-01-15], "-9.99", 3)
      [sub] = SubscriptionDetector.detect(txs)
      assert sub.status in [:active, :cancelled]
    end
  end
end
