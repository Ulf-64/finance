defmodule FinanceWeb.SubscriptionLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Transactions

  defp create_transaction(scope, attrs) do
    base = %{
      booking_date: Date.utc_today(),
      value_date: Date.utc_today(),
      status: "Gebucht",
      payer: nil,
      payee: "Whatever",
      purpose: "x",
      iban: "DE89370400440532013000",
      amount: "-10.00",
      creditor_id: nil,
      mandate_reference: nil,
      customer_reference: nil
    }

    {:ok, transaction} = Transactions.create_transaction(scope, Map.merge(base, attrs))
    transaction
  end

  defp monthly_subscription(scope, payee, amount, count) do
    today = Date.utc_today()

    for i <- 0..(count - 1) do
      create_transaction(scope, %{
        payee: payee,
        amount: amount,
        booking_date: Date.add(today, -i * 30),
        purpose: "#{payee}-#{i}"
      })
    end
  end

  describe "Index" do
    test "renders header and empty state when no subscriptions detected", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "Abos"
      assert html =~ "Noch keine wiederkehrenden Buchungen erkannt"
    end

    test "summary card shows zero counts on an empty database", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, "#subscription-summary")
      assert render(view) =~ "0 wiederkehrende Buchungen erkannt"
    end

    test "lists a detected monthly subscription with metadata", %{conn: conn, scope: scope} do
      monthly_subscription(scope, "Netflix", "-9.99", 4)

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "Netflix"
      assert html =~ "Monatlich"
      # 4 monthly bookings
      assert html =~ "4 Buchungen"
      assert html =~ "9,99"
    end

    test "summary aggregates monthly expenses and income separately", %{conn: conn, scope: scope} do
      monthly_subscription(scope, "Netflix", "-9.99", 4)
      monthly_subscription(scope, "Arbeitgeber", "2500.00", 4)

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      # Both directions show up in the summary
      assert html =~ "9,99"
      assert html =~ "2.500"
      assert html =~ "Netto pro Monat"
    end

    test "lists expense and income subscriptions sorted by absolute monthly impact", %{
      conn: conn,
      scope: scope
    } do
      monthly_subscription(scope, "Netflix", "-9.99", 4)
      monthly_subscription(scope, "Arbeitgeber", "2500.00", 4)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      html = render(view)
      employer_pos = :binary.match(html, "Arbeitgeber") |> elem(0)
      netflix_pos = :binary.match(html, "Netflix") |> elem(0)

      # Arbeitgeber (2500/mo) > Netflix (9.99/mo) — employer must come first
      assert employer_pos < netflix_pos
    end

    test "each subscription card links to a filtered transactions view", %{
      conn: conn,
      scope: scope
    } do
      monthly_subscription(scope, "Netflix", "-9.99", 4)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, ~s|a[href*="/transactions?q=Netflix"]|)
    end

    test "shows the cadence label correctly for non-monthly patterns", %{conn: conn, scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        create_transaction(scope, %{
          payee: "GEZ",
          amount: "-55.08",
          booking_date: Date.add(today, -i * 91),
          purpose: "gez-#{i}"
        })
      end

      {:ok, _view, html} = live(conn, ~p"/subscriptions")
      assert html =~ "GEZ"
      assert html =~ "Quartalsweise"
    end

    test "an annual subscription leads with the booking amount, not the monthly share",
         %{conn: conn, scope: scope} do
      # 54 € once a year used to render as "-4,50 € / Monat" and nothing else —
      # the amount that actually leaves the account appeared nowhere on the card.
      today = Date.utc_today()

      for i <- 0..2 do
        create_transaction(scope, %{
          payee: "Vereinsbeitrag",
          amount: "-54.00",
          booking_date: Date.add(today, -i * 365),
          purpose: "beitrag-#{i}"
        })
      end

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "Jährlich"
      assert html =~ "-54,00 €"
      assert html =~ "je Buchung"
      # The normalized value stays available, but as secondary context.
      assert html =~ "-4,50 €"
    end

    test "a monthly subscription does not repeat the same amount twice",
         %{conn: conn, scope: scope} do
      monthly_subscription(scope, "Netflix", "-17.99", 3)

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "-17,99 €"
      assert html =~ "je Buchung"
      # For a monthly cadence the monthly equivalent IS the booking amount,
      # so the "≙ … / Monat" line is suppressed.
      refute html =~ "≙"
    end

    test "a biweekly subscription shows both the booking amount and the monthly share",
         %{conn: conn, scope: scope} do
      today = Date.utc_today()

      for i <- 0..3 do
        create_transaction(scope, %{
          payee: "Sparplan",
          amount: "-20.00",
          booking_date: Date.add(today, -i * 14),
          purpose: "sparplan-#{i}"
        })
      end

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "-20,00 €"
      # 20 € × 26 / 12 — the figure the monthly totals are built from.
      assert html =~ "-43,33 €"
    end

    test "shows stability badge with variance for non-very-stable subs", %{
      conn: conn,
      scope: scope
    } do
      today = Date.utc_today()

      # ±8% — falls into :stable bucket
      [
        {"-85.00", 0},
        {"-92.00", 30},
        {"-88.00", 60},
        {"-90.00", 90}
      ]
      |> Enum.each(fn {amount, days_ago} ->
        create_transaction(scope, %{
          payee: "Stadtwerke",
          amount: amount,
          booking_date: Date.add(today, -days_ago),
          purpose: "strom-#{days_ago}"
        })
      end)

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "Stadtwerke"
      assert html =~ "Stabil ("
    end

    test "transactions_imported broadcast triggers a re-detection", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute render(view) =~ "Netflix"

      monthly_subscription(scope, "Netflix", "-9.99", 4)
      Transactions.broadcast(scope.user.id, {:transactions_imported, 4})

      assert render(view) =~ "Netflix"
    end

    test "transactions_bulk_updated broadcast triggers a re-detection", %{
      conn: conn,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute render(view) =~ "Netflix"

      monthly_subscription(scope, "Netflix", "-9.99", 4)
      Transactions.broadcast(scope.user.id, {:transactions_bulk_updated, 4})

      assert render(view) =~ "Netflix"
    end

    test "transaction_updated broadcast is a no-op (no re-detection)", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute render(view) =~ "Netflix"

      # Insert subs and fire transaction_updated. Subscription list must stay
      # empty — single-row updates are explicitly ignored to avoid CPU churn
      # during async classification.
      monthly_subscription(scope, "Netflix", "-9.99", 4)
      [tx | _] = Transactions.list_transactions(scope)
      Transactions.broadcast(scope.user.id, {:transaction_updated, tx})

      refute render(view) =~ "Netflix"
    end

    test "shows price anomaly badge when latest booking deviates from history", %{
      conn: conn,
      scope: scope
    } do
      today = Date.utc_today()

      # 3 stable bookings around -50,00 €, then a recent one at -56,00 €.
      # Median = 50, latest = 56 → +12% delta. Above the 10% anomaly
      # threshold, below the 25% sub-rejection threshold.
      [
        {"-50.00", 90},
        {"-50.00", 60},
        {"-50.00", 30},
        {"-56.00", 0}
      ]
      |> Enum.each(fn {amount, days_ago} ->
        create_transaction(scope, %{
          payee: "Strom",
          amount: amount,
          booking_date: Date.add(today, -days_ago),
          purpose: "strom-#{days_ago}"
        })
      end)

      {:ok, _view, html} = live(conn, ~p"/subscriptions")
      assert html =~ "Strom"
      assert html =~ "Preisänderung"
      assert html =~ "auf -56,00 €"
    end
  end

  describe "Stale-data hint" do
    test "hidden when there are no transactions at all", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute has_element?(view, "#stale-data-hint")
    end

    test "hidden when the latest booking is within 14 days of today", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      create_transaction(scope, %{payee: "X", purpose: "p", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute has_element?(view, "#stale-data-hint")
    end

    test "hidden when the latest booking is exactly 14 days behind", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      create_transaction(scope, %{payee: "X", purpose: "p", booking_date: Date.add(today, -14)})

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute has_element?(view, "#stale-data-hint")
    end

    test "shown when the latest booking is 15 days behind (one past the threshold)",
         %{conn: conn, scope: scope} do
      today = Date.utc_today()
      create_transaction(scope, %{payee: "X", purpose: "p", booking_date: Date.add(today, -15)})

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      assert has_element?(view, "#stale-data-hint")
    end

    test "shown when the latest booking is well behind today", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      old = Date.add(today, -60)
      create_transaction(scope, %{payee: "X", purpose: "p", booking_date: old})

      {:ok, view, _html} = live(conn, ~p"/transactions")
      # Stale-hint lives on /subscriptions, not /transactions
      refute has_element?(view, "#stale-data-hint")

      {:ok, view2, _html2} = live(conn, ~p"/subscriptions")
      assert has_element?(view2, "#stale-data-hint")
      html = render(view2)
      assert html =~ "60 Tagen"
      assert html =~ "Letzte importierte Buchung"
    end

    test "active subscription stays active when imports are old (the McFit case)", %{
      conn: conn,
      scope: scope
    } do
      # Replicates the bug report: monthly sub, last booking 60 days before
      # today. Old behavior: marked cancelled (60 > 45 threshold). Fixed
      # behavior: anchored on the dataset's max booking_date → 0 days gap
      # → active.
      today = Date.utc_today()
      latest = Date.add(today, -60)

      for i <- 0..3 do
        create_transaction(scope, %{
          payee: "McFit",
          amount: "-29.90",
          booking_date: Date.add(latest, -i * 30),
          purpose: "mcfit-#{i}"
        })
      end

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      assert has_element?(view, "#subscriptions-active")
      refute has_element?(view, "#subscriptions-cancelled")
      assert render(view) =~ "McFit"
    end
  end

  describe "Active vs. Cancelled" do
    # Builds a monthly sub with bookings ending `last_offset_days` ago.
    # `last_offset_days = 0` → most recent booking is today (→ active).
    # `last_offset_days = 90` → last booking 90 days ago (→ cancelled).
    defp monthly_sub_ending(scope, payee, amount, count, last_offset_days) do
      latest_date = Date.add(Date.utc_today(), -last_offset_days)

      for i <- 0..(count - 1) do
        create_transaction(scope, %{
          payee: payee,
          amount: amount,
          booking_date: Date.add(latest_date, -i * 30),
          purpose: "#{payee}-#{i}"
        })
      end
    end

    test "active subscriptions land in #subscriptions-active and not in #subscriptions-cancelled",
         %{conn: conn, scope: scope} do
      monthly_sub_ending(scope, "Netflix", "-9.99", 4, 0)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, "#subscriptions-active")
      refute has_element?(view, "#subscriptions-cancelled")
      assert render(view) =~ "Netflix"
    end

    test "cancelled subscriptions land in #subscriptions-cancelled disclosure",
         %{conn: conn, scope: scope} do
      # Monthly threshold = 45 days. The sub's last booking is 90 days ago,
      # but we need a NEWER unrelated booking to anchor `as_of` to "now"
      # — otherwise the stale-data fix would treat the sub's last_seen
      # as the dataset's current frontier and mark it :active.
      monthly_sub_ending(scope, "OldNetflix", "-9.99", 4, 90)

      create_transaction(scope, %{
        payee: "Stadtwerke",
        purpose: "anchor",
        booking_date: Date.utc_today()
      })

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, "#subscriptions-cancelled")
      refute has_element?(view, "#subscriptions-active")

      html = render(view)
      assert html =~ "OldNetflix"
      assert html =~ "gekündigte"
      assert html =~ "Gekündigt"
    end

    test "summary monthly totals only count active subscriptions", %{conn: conn, scope: scope} do
      # One active sub (€20/mo) + one cancelled sub (€100/mo).
      # Summary should show €20/mo, NOT €120/mo.
      monthly_sub_ending(scope, "ActiveSub", "-20.00", 4, 0)
      monthly_sub_ending(scope, "CancelledSub", "-100.00", 4, 90)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      summary_html = view |> element("#subscription-summary") |> render()

      # Active total of €20.00 must show (German format)
      assert summary_html =~ "20,00 €"
      # The cancelled sub's monthly cost (€100.00) must NOT inflate the summary,
      # and the combined total (€120.00) must not appear either
      refute summary_html =~ "100,00 €"
      refute summary_html =~ "120,00"
    end

    test "cancelled income surfaces a warning hint in the summary widget", %{
      conn: conn,
      scope: scope
    } do
      # Build a cancelled income sub (positive amount, last booking 90 days ago)
      # plus an unrelated newer anchor so the dataset's `as_of` advances past
      # the income's last_seen → income gets marked :cancelled.
      latest = Date.add(Date.utc_today(), -90)

      for i <- 0..3 do
        create_transaction(scope, %{
          payer: "Renten Service",
          payee: "Empfänger",
          amount: "979.97",
          booking_date: Date.add(latest, -i * 30),
          purpose: "RV-RENTE-#{i}"
        })
      end

      # Anchor — moves `latest_booking_date` to today so the income sub
      # ages out beyond its 45-day threshold.
      create_transaction(scope, %{
        payee: "Stadtwerke",
        purpose: "anchor",
        booking_date: Date.utc_today()
      })

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, "#cancelled-income-hint")
      html = render(view)
      assert html =~ "überfällig"
      # Cancelled section should auto-expand so the user can see Renten Service
      assert html =~ "Renten Service"
    end

    test "summary hides the cancelled-income hint when there are no cancelled income subs",
         %{conn: conn, scope: scope} do
      monthly_sub_ending(scope, "Netflix", "-9.99", 4, 90)

      create_transaction(scope, %{
        payee: "Stadtwerke",
        purpose: "anchor",
        booking_date: Date.utc_today()
      })

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      refute has_element?(view, "#cancelled-income-hint")
    end

    test "both sections coexist when there are active AND cancelled subs", %{
      conn: conn,
      scope: scope
    } do
      monthly_sub_ending(scope, "Active", "-10.00", 4, 0)
      monthly_sub_ending(scope, "Old", "-15.00", 4, 90)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")

      assert has_element?(view, "#subscriptions-active")
      assert has_element?(view, "#subscriptions-cancelled")
    end

    test "verwerfen entfernt die Sub aus der Liste und zeigt sie unter Dismissed", %{
      conn: conn,
      scope: scope
    } do
      monthly_sub_ending(scope, "Netflix", "-9.99", 4, 0)

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      assert render(view) =~ "Netflix"

      view |> element(~s|button[phx-value-counterparty="Netflix"]|, "verwerfen") |> render_click()

      # Active list no longer shows Netflix
      refute has_element?(view, "#subscriptions-active")
      # But the dismissed disclosure does
      assert has_element?(view, "#subscriptions-dismissed")
      assert render(view) =~ "Netflix"
    end

    test "wiederherstellen bringt eine verworfene Sub zurück", %{conn: conn, scope: scope} do
      monthly_sub_ending(scope, "Netflix", "-9.99", 4, 0)
      {:ok, _} = Finance.Transactions.dismiss_subscription(scope, "Netflix")

      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      assert has_element?(view, "#subscriptions-dismissed")
      refute has_element?(view, "#subscriptions-active")

      view |> element("button", "wiederherstellen") |> render_click()

      assert has_element?(view, "#subscriptions-active")
      refute has_element?(view, "#subscriptions-dismissed")
    end

    test "cancelled card uses 'Erwartet war' instead of 'Nächste ~'", %{conn: conn, scope: scope} do
      # See note in "cancelled disclosure" test — anchor today's frontier
      # so the stale-data fix doesn't keep the sub :active.
      monthly_sub_ending(scope, "Old", "-10.00", 4, 90)

      create_transaction(scope, %{
        payee: "Stadtwerke",
        purpose: "anchor",
        booking_date: Date.utc_today()
      })

      {:ok, _view, html} = live(conn, ~p"/subscriptions")

      assert html =~ "Erwartet war"
      refute html =~ "Nächste ~"
    end
  end
end
