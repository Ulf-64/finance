defmodule FinanceWeb.ReportLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Transactions

  defp create_transaction(scope, attrs) do
    base = %{
      booking_date: Date.utc_today(),
      value_date: Date.utc_today(),
      status: "Gebucht",
      payer: "Max",
      payee: "Whatever",
      purpose: "x",
      transaction_type: "Lastschrift",
      iban: "DE89370400440532013000",
      amount: "-10.00",
      creditor_id: "DE98ZZZ09999999999",
      mandate_reference: "M-1",
      customer_reference: "K-1"
    }

    {:ok, transaction} = Transactions.create_transaction(scope, Map.merge(base, attrs))
    transaction
  end

  describe "Index" do
    test "renders header and date inputs prefilled with current month", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports")

      today = Date.utc_today()
      first = Date.beginning_of_month(today) |> Date.to_iso8601()
      assert html =~ "Auswertungen"
      assert html =~ ~s(name="from")
      assert html =~ ~s(value="#{first}")
      assert html =~ ~s(value="#{Date.to_iso8601(today)}")
    end

    test "shows the last 12 months above the expenses by category", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#cashflow, #expenses")
        |> LazyHTML.attribute("id")

      assert ids == ["cashflow", "expenses"]
    end

    test "shows empty state when there are no expenses in range", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports")
      assert html =~ "Keine Ausgaben im gewählten Zeitraum"
    end

    test "renders category rows and total in the table", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      {:ok, utilities} = Transactions.find_or_create_group(scope.user.id, "Versorger")

      create_transaction(scope, %{group_id: food.id, amount: "-25.50"})
      create_transaction(scope, %{group_id: utilities.id, amount: "-80.00"})

      {:ok, _view, html} = live(conn, ~p"/reports")

      assert html =~ "Lebensmittel"
      assert html =~ "25,50"
      assert html =~ "Versorger"
      assert html =~ "80,00"
      # Gesamt-Zeile
      assert html =~ "Gesamt"
      assert html =~ "105,50"
    end

    test "shows income per category next to the expenses", %{conn: conn, scope: scope} do
      {:ok, salary} = Transactions.find_or_create_group(scope.user.id, "Gehalt")
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{group_id: salary.id, amount: "3000.00"})
      create_transaction(scope, %{group_id: food.id, amount: "-25.50"})

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#income-category-#{salary.id}", "3.000,00")
      assert has_element?(view, "#income-chart circle[data-category='Gehalt']")
      refute has_element?(view, "#income-category-#{food.id}")
      assert has_element?(view, "#expense-category-#{food.id}", "25,50")
      refute has_element?(view, "#expense-category-#{salary.id}")
    end

    test "leaves transfer categories out of income and expenses", %{conn: conn, scope: scope} do
      {:ok, bitcoin} =
        Transactions.create_group(scope, %{name: "Bitcoin", transfer: true})

      create_transaction(scope, %{group_id: bitcoin.id, amount: "800.00"})
      create_transaction(scope, %{group_id: bitcoin.id, amount: "-500.00"})

      {:ok, view, _html} = live(conn, ~p"/reports")

      refute has_element?(view, "#income-category-#{bitcoin.id}")
      refute has_element?(view, "#expense-category-#{bitcoin.id}")
      assert has_element?(view, "#income", "Keine Einnahmen im gewählten Zeitraum")
    end

    test "shows an empty state when there is no income in range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")
      assert has_element?(view, "#income", "Keine Einnahmen im gewählten Zeitraum")
    end

    test "sums per currency and switches with the filter", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      {:ok, travel} = Transactions.find_or_create_group(scope.user.id, "Reisen")
      {:ok, travel} = Transactions.update_group(travel, %{currency: "USD"})

      create_transaction(scope, %{group_id: food.id, amount: "-10.00"})

      # Provider currency is not user-castable; set the USD booking directly.
      {:ok, usd} =
        Transactions.create_transaction(scope, %{
          booking_date: Date.utc_today(),
          value_date: Date.utc_today(),
          payee: "Hotel",
          purpose: "Nacht",
          amount: "-20.00",
          group_id: travel.id
        })

      usd
      |> Ecto.Changeset.change(%{currency: "USD"})
      |> Finance.Repo.update!()

      {:ok, view, html} = live(conn, ~p"/reports")

      assert has_element?(view, "#report-currency")
      assert html =~ "10,00"
      refute html =~ "30,00"

      html =
        view
        |> form("#report-filter", %{"currency" => "USD"})
        |> render_change()

      assert html =~ "20,00"
      refute html =~ "30,00"
    end

    test "draws a ring segment per top-level category", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      create_transaction(scope, %{group_id: food.id, amount: "-42.00"})

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#expenses-chart circle[data-category='Lebensmittel']", "42,00")
    end

    test "filter form updates the displayed period", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      # Outside the window we'll filter to:
      create_transaction(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: ~D[2020-01-15]
      })

      {:ok, view, _html} = live(conn, ~p"/reports")
      refute render(view) =~ "Lebensmittel"

      view
      |> form("#report-filter", %{"from" => "2020-01-01", "to" => "2020-01-31"})
      |> render_change()

      assert render(view) =~ "Lebensmittel"
      assert render(view) =~ "100"
    end

    test "filter keeps current window when given malformed dates", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: ~D[2020-01-15]
      })

      {:ok, view, _html} = live(conn, ~p"/reports")

      # First establish a known window so we can detect the fallback behaviour
      view
      |> form("#report-filter", %{"from" => "2020-01-01", "to" => "2020-01-31"})
      |> render_change()

      assert render(view) =~ "Lebensmittel"

      # Submitting garbage must NOT widen/reset the window; both inputs keep
      # the previous values (parse_date/1 returns nil → `|| previous`).
      view
      |> form("#report-filter", %{"from" => "not-a-date", "to" => "also-bad"})
      |> render_change()

      html = render(view)
      assert html =~ ~s(value="2020-01-01")
      assert html =~ ~s(value="2020-01-31")
      assert html =~ "Lebensmittel"
    end

    test "filter falls back when given empty date strings", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: ~D[2020-01-15]
      })

      {:ok, view, _html} = live(conn, ~p"/reports")

      view
      |> form("#report-filter", %{"from" => "2020-01-01", "to" => "2020-01-31"})
      |> render_change()

      view
      |> form("#report-filter", %{"from" => "", "to" => ""})
      |> render_change()

      html = render(view)
      assert html =~ ~s(value="2020-01-01")
      assert html =~ ~s(value="2020-01-31")
    end
  end

  describe "Zeitraum-Navigation" do
    test "starts on the current month and cannot step into the future", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      today = Date.utc_today()
      assert has_element?(view, "#report-period", Integer.to_string(today.year))
      assert has_element?(view, "#period-month[aria-pressed=true]")
      assert has_element?(view, "#period-next[disabled]")
    end

    test "stepping back shows the whole previous month", %{conn: conn, scope: scope} do
      last_month = Date.utc_today() |> Date.beginning_of_month() |> Date.add(-1)
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-33.00",
        booking_date: Date.beginning_of_month(last_month),
        value_date: Date.beginning_of_month(last_month)
      })

      {:ok, view, _html} = live(conn, ~p"/reports")
      refute has_element?(view, "#expense-category-#{food.id}")

      view |> element("#period-prev") |> render_click()

      from = last_month |> Date.beginning_of_month() |> Date.to_iso8601()
      assert has_element?(view, "#report-filter input[name=from][value='#{from}']")

      assert has_element?(
               view,
               "#report-filter input[name=to][value='#{Date.to_iso8601(last_month)}']"
             )

      assert has_element?(view, "#expense-category-#{food.id}", "33,00")
      refute has_element?(view, "#period-next[disabled]")
    end

    test "quarter and year cover their whole calendar span", %{conn: conn} do
      today = Date.utc_today()
      {:ok, view, _html} = live(conn, ~p"/reports")

      view |> element("#period-year") |> render_click()
      assert has_element?(view, "#report-period", Integer.to_string(today.year))
      assert has_element?(view, "#report-filter input[name=from][value='#{today.year}-01-01']")

      view |> element("#period-quarter") |> render_click()
      quarter = div(today.month - 1, 3) + 1
      assert has_element?(view, "#report-period", "#{quarter}. Quartal #{today.year}")
    end

    test "a full month compares with the whole month before", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      view |> element("#period-prev") |> render_click()

      before = Date.utc_today() |> Date.beginning_of_month() |> Date.shift(month: -2)

      assert render(view) =~
               "#{Calendar.strftime(before, "%d.%m.%Y")} – #{Calendar.strftime(Date.end_of_month(before), "%d.%m.%Y")}"
    end

    test "category rows show the change against the previous period", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-100.00",
        booking_date: ~D[2020-01-10],
        value_date: ~D[2020-01-10]
      })

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-150.00",
        booking_date: ~D[2020-02-10],
        value_date: ~D[2020-02-10]
      })

      {:ok, view, _html} = live(conn, ~p"/reports")

      view
      |> form("#report-filter", %{"from" => "2020-02-01", "to" => "2020-02-29"})
      |> render_change()

      assert has_element?(view, "#expense-category-#{food.id}", "+50,0 %")
    end
  end

  describe "Periodenvergleich" do
    test "shows three stat cards (Ausgaben/Einnahmen/Netto)", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#period-summary")
      assert render(view) =~ "Ausgaben"
      assert render(view) =~ "Einnahmen"
      assert render(view) =~ "Netto"
    end

    test "delta-% compares current period against same-length previous period", %{
      conn: conn,
      scope: scope
    } do
      # February 2026 = 28 days. Previous period = 04.01.–31.01. (28 days).
      create_transaction(scope, %{
        amount: "-100.00",
        booking_date: ~D[2026-01-15],
        purpose: "prev"
      })

      create_transaction(scope, %{
        amount: "-150.00",
        booking_date: ~D[2026-02-15],
        purpose: "curr"
      })

      {:ok, view, _html} =
        live(conn, ~p"/reports?_=ignored")

      view
      |> form("#report-filter", %{"from" => "2026-02-01", "to" => "2026-02-28"})
      |> render_change()

      # Expenses went up by 50%: (150-100)/100 = +50%
      assert render(view) =~ "+50"
    end

    test "shows the previous period date range as caption", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      view
      |> form("#report-filter", %{"from" => "2026-02-01", "to" => "2026-02-28"})
      |> render_change()

      # Previous period of equal length = 04.01.2026 – 31.01.2026
      assert render(view) =~ "04.01.2026"
      assert render(view) =~ "31.01.2026"
    end
  end

  describe "Top-Empfänger" do
    test "lists top counterparties for the selected period", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "Edeka", amount: "-20.00", booking_date: ~D[2026-02-15]})
      create_transaction(scope, %{payee: "Edeka", amount: "-30.00", booking_date: ~D[2026-02-20]})
      create_transaction(scope, %{payee: "REWE", amount: "-15.00", booking_date: ~D[2026-02-22]})

      {:ok, view, _html} = live(conn, ~p"/reports")

      view
      |> form("#report-filter", %{"from" => "2026-02-01", "to" => "2026-02-28"})
      |> render_change()

      assert has_element?(view, "#top-counterparties")
      html = render(view)
      assert html =~ "Edeka"
      assert html =~ "REWE"
      assert html =~ "50"
    end

    test "hides the top-counterparties section when no expenses in the period", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")
      refute has_element?(view, "#top-counterparties")
    end
  end

  describe "Anomalien" do
    test "the anomalies section is hidden when no anomalies are detected", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")
      refute has_element?(view, "#anomalies")
    end

    test "renders an anomaly row when last-complete-month exceeds baseline by >30%", %{
      conn: conn,
      scope: scope
    } do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      # 3 baseline months at €100, comparison month at €160 (+60% → :high)
      for m <- 0..2 do
        create_transaction(scope, %{
          group_id: food.id,
          amount: "-100.00",
          booking_date: Date.shift(baseline_start, month: m, day: 14),
          purpose: "base-#{m}"
        })
      end

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-160.00",
        booking_date: Date.add(comparison_month, 14),
        purpose: "comp"
      })

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#anomalies")
      html = render(view)
      assert html =~ "Lebensmittel"
      assert html =~ "+60 %"
      assert html =~ "hoch"
    end

    test "anomaly link navigates to /transactions filtered to that group + comparison month",
         %{conn: conn, scope: scope} do
      today = Date.utc_today()
      comparison_month = today |> Date.beginning_of_month() |> Date.shift(month: -1)
      baseline_start = Date.shift(comparison_month, month: -3)

      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      for m <- 0..2 do
        create_transaction(scope, %{
          group_id: food.id,
          amount: "-100.00",
          booking_date: Date.shift(baseline_start, month: m, day: 14),
          purpose: "b-#{m}"
        })
      end

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-160.00",
        booking_date: Date.add(comparison_month, 14),
        purpose: "c"
      })

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, ~s|#anomalies a[href*="group_id=#{food.id}"]|)

      assert has_element?(
               view,
               ~s|#anomalies a[href*="from=#{Date.to_iso8601(comparison_month)}"]|
             )
    end
  end

  describe "Budgets" do
    test "the budget section is hidden when no group has a budget_amount", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")
      refute has_element?(view, "#budgets")
    end

    test "renders a budget bar per group with a budget_amount", %{conn: conn, scope: scope} do
      today = Date.utc_today()

      {:ok, food} =
        Transactions.create_group(scope, %{name: "Lebensmittel", budget_amount: "200.00"})

      create_transaction(scope, %{group_id: food.id, amount: "-80.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#budgets")
      html = render(view)
      assert html =~ "Lebensmittel"
      assert html =~ "80"
      assert html =~ "200"
      # 80 / 200 = 40%
      assert html =~ "40 %"
    end

    test "uses warning color when spend is between 75% and 100%", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "100.00"})
      create_transaction(scope, %{group_id: food.id, amount: "-85.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      html = render(view)
      assert html =~ "85 %"
      assert html =~ "bg-warning"
    end

    test "uses error color when over budget (>= 100%)", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      {:ok, food} = Transactions.create_group(scope, %{name: "Food", budget_amount: "50.00"})
      create_transaction(scope, %{group_id: food.id, amount: "-75.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      html = render(view)
      # 75 / 50 = 150%
      assert html =~ "150 %"
      assert html =~ "bg-error"
    end

    test "labels non-monthly budgets with their interval", %{conn: conn, scope: scope} do
      today = Date.utc_today()

      {:ok, food} =
        Transactions.create_group(scope, %{
          name: "Versicherung",
          budget_amount: "1200.00",
          budget_interval: "yearly"
        })

      create_transaction(scope, %{group_id: food.id, amount: "-80.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#budgets", "jährlich")
    end

    test "hides categories that are not shown in reports", %{conn: conn, scope: scope} do
      today = Date.utc_today()

      {:ok, hidden} =
        Transactions.create_group(scope, %{
          name: "Versteckt",
          budget_amount: "100.00",
          show_in_reports: false
        })

      create_transaction(scope, %{group_id: hidden.id, amount: "-50.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      refute has_element?(view, "#budgets")
    end

    test "keeps categories out of the ring when show_in_diagrams is false",
         %{conn: conn, scope: scope} do
      today = Date.utc_today()

      {:ok, hidden} =
        Transactions.create_group(scope, %{
          name: "Ohne Diagramm",
          budget_amount: "100.00",
          show_in_diagrams: false
        })

      {:ok, shown} = Transactions.create_group(scope, %{name: "Mit Diagramm"})

      create_transaction(scope, %{group_id: hidden.id, amount: "-50.00", booking_date: today})
      create_transaction(scope, %{group_id: shown.id, amount: "-30.00", booking_date: today})

      {:ok, view, _html} = live(conn, ~p"/reports")

      refute has_element?(view, "#expenses-chart circle[data-category='Ohne Diagramm']")
      assert has_element?(view, "#expenses-chart circle[data-category='Mit Diagramm']")
      # The list and the budget still count it.
      assert has_element?(view, "#expense-category-#{hidden.id}", "50,00")
      assert has_element?(view, "#budget-category-#{hidden.id}")
    end
  end

  describe "Cashflow-Trend" do
    test "renders the cashflow chart container", %{conn: conn, scope: scope} do
      create_transaction(scope, %{amount: "-50.00", booking_date: Date.utc_today()})

      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#cashflow-chart")
    end

    test "shows empty-state copy when no cashflow data", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/reports")
      assert html =~ "Noch keine Buchungen in den letzten"
    end

    test "draws twelve months of income and expense bars", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      create_transaction(scope, %{amount: "1000.00", booking_date: today, purpose: "salary"})
      create_transaction(scope, %{amount: "-400.00", booking_date: today, purpose: "rent"})

      {:ok, view, _html} = live(conn, ~p"/reports")

      month = today |> Date.beginning_of_month() |> Date.to_iso8601()
      html = view |> element("#cashflow-chart") |> render()

      assert length(Regex.scan(~r/data-month=/, html)) == 12
      assert has_element?(view, "#cashflow-chart g[data-month='#{month}'] rect")
    end

    test "the bars end with the selected period", %{conn: conn, scope: scope} do
      create_transaction(scope, %{amount: "-42.00", booking_date: ~D[2020-06-15]})

      {:ok, view, _html} = live(conn, ~p"/reports")

      view
      |> form("#report-filter", %{"from" => "2020-01-01", "to" => "2020-12-31"})
      |> render_change()

      assert has_element?(view, "#cashflow-chart g[data-month='2020-12-01']")
      refute has_element?(view, "#cashflow-chart g[data-month='2021-01-01']")
    end
  end

  describe "Kategoriegruppen" do
    alias Finance.CategoryGroups

    setup %{scope: scope} do
      {:ok, privat} = CategoryGroups.create(scope, %{"name" => "Privat"})

      {:ok, kino} =
        Transactions.create_group(scope, %{
          name: "Kino",
          budget_amount: "50",
          category_group_id: privat.id
        })

      {:ok, essen} =
        Transactions.create_group(scope, %{
          name: "Essen",
          budget_amount: "100",
          category_group_id: privat.id
        })

      create_transaction(scope, %{group_id: kino.id, amount: "-20.00", purpose: "kino"})
      create_transaction(scope, %{group_id: essen.id, amount: "-30.00", purpose: "essen"})

      %{privat: privat, kino: kino, essen: essen}
    end

    test "the expense table shows a subtotal per group above its categories", %{
      conn: conn,
      privat: privat,
      kino: kino
    } do
      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#expense-group-#{privat.id}[data-depth='0']", "50,00")
      assert has_element?(view, "#expense-category-#{kino.id}[data-depth='1']", "20,00")
    end

    test "the ring sums the top level", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#expenses-chart circle[data-category='Privat']", "50,00")
      refute has_element?(view, "#expenses-chart circle[data-category='Kino']")
    end

    test "budgets are grouped with a summed group row", %{
      conn: conn,
      privat: privat,
      essen: essen
    } do
      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(view, "#budget-group-#{privat.id}", "150,00")
      assert has_element?(view, "#budget-category-#{essen.id}", "100,00")
    end

    test "category rows link to the per-category report", %{conn: conn, kino: kino} do
      {:ok, view, _html} = live(conn, ~p"/reports")

      assert has_element?(
               view,
               ~s|#expense-category-#{kino.id} a[href="/reports/categories/#{kino.id}"]|
             )
    end
  end

  describe "account report" do
    test "restricts figures to the selected account or account group", %{conn: conn, scope: scope} do
      {:ok, group} = Finance.AccountGroups.create(scope, %{name: "Gemeinsam"})

      {:ok, shared} =
        Finance.Accounts.create_account(scope, %{name: "Haushalt", account_group_id: group.id})

      {:ok, private} = Finance.Accounts.create_account(scope, %{name: "Privat"})

      create_transaction(scope, %{account_id: shared.id, amount: "-111.00", purpose: "a"})
      create_transaction(scope, %{account_id: private.id, amount: "-222.00", purpose: "b"})

      {:ok, view, _html} = live(conn, ~p"/reports")
      assert view |> element("#period-summary") |> render() =~ "333,00"

      from = Date.utc_today() |> Date.beginning_of_month() |> Date.to_iso8601()
      to = Date.utc_today() |> Date.to_iso8601()

      view
      |> form("#report-filter", %{"from" => from, "to" => to, "accounts" => "group-#{group.id}"})
      |> render_change()

      summary = view |> element("#period-summary") |> render()
      assert summary =~ "111,00"
      refute summary =~ "333,00"

      view
      |> form("#report-filter", %{
        "from" => from,
        "to" => to,
        "accounts" => "account-#{private.id}"
      })
      |> render_change()

      assert view |> element("#period-summary") |> render() =~ "222,00"
    end
  end

  describe "Ungewöhnliche Buchungen" do
    test "the section is hidden when no booking stands out", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/reports")
      refute has_element?(view, "#booking-anomalies")
    end

    test "renders a booking far above the counterparty's usual amount", %{
      conn: conn,
      scope: scope
    } do
      today = Date.utc_today()

      for {offset, amount} <- [
            {-90, "-100.00"},
            {-60, "-100.00"},
            {-30, "-100.00"},
            {0, "-240.00"}
          ] do
        create_transaction(scope, %{
          booking_date: Date.add(today, offset),
          value_date: Date.add(today, offset),
          payee: "Stadtwerke",
          amount: amount,
          purpose: "Abschlag #{offset}"
        })
      end

      {:ok, view, html} = live(conn, ~p"/reports")

      assert has_element?(view, "#booking-anomalies")
      assert html =~ "Stadtwerke"
      assert html =~ "240,00"
      assert html =~ "100,00"
      assert html =~ "+140 %"
      assert html =~ "hoch"
      assert has_element?(view, ~s|#booking-anomalies a[href*="q=Stadtwerke"]|)
    end
  end
end
