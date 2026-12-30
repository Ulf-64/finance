defmodule FinanceWeb.TransactionLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Accounts
  alias Finance.Transactions

  # Bookings are edited in the details column, which opens on a row click.
  defp open_details(view, transaction) do
    view |> element("#open-#{transaction.id}") |> render_click()
    view
  end

  # The browser hook pushes the row id and the pointer position on right-click.
  defp open_context_menu(view, transaction) do
    render_hook(view, "open_context_menu", %{"id" => transaction.id, "x" => 120, "y" => 80})
    view
  end

  defp create_transaction(scope, attrs) do
    base = %{
      booking_date: ~D[2026-01-15],
      value_date: ~D[2026-01-16],
      status: "Gebucht",
      payer: "Max Mustermann",
      payee: "Stadtwerke",
      purpose: "Stromrechnung",
      transaction_type: "Lastschrift",
      iban: "DE89370400440532013000",
      amount: "-42.50",
      creditor_id: "DE98ZZZ09999999999",
      mandate_reference: "M-12345",
      customer_reference: "K-67890"
    }

    {:ok, transaction} = Transactions.create_transaction(scope, Map.merge(base, attrs))
    transaction
  end

  describe "Index" do
    test "renders header and empty state when no transactions exist", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "Transaktionen"
      assert html =~ "Noch keine Transaktionen"
    end

    test "gives each merchant a tile, stable across booking-text variants", %{
      conn: conn,
      scope: scope
    } do
      create_transaction(scope, %{payee: "EDEKA.KELS.0432/MUELHEIM", purpose: "Einkauf 1"})
      create_transaction(scope, %{payee: "EDK.LMM.PASCHMANN/MUELHEIM.RUHR", purpose: "Einkauf 2"})
      create_transaction(scope, %{payee: "ALDI.SUED/Muelheim.an.d", purpose: "Einkauf 3"})

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      hue = FinanceWeb.MerchantIcon.hue("EDEKA")

      # Both Edeka spellings resolve to one tile — same hue, twice.
      assert length(String.split(html, "--merchant-hue: #{hue}")) - 1 == 2
      assert html =~ ~s|title="EDEKA"|
      # Aldi is a different merchant, so a different hue.
      refute FinanceWeb.MerchantIcon.hue("ALDI") == hue
      assert html =~ "--merchant-hue: #{FinanceWeb.MerchantIcon.hue("ALDI")}"
    end

    test "falls back to a category symbol when the payee carries no name", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      create_transaction(scope, %{
        payee: "NOTPROVIDED",
        payer: "ISSUER",
        purpose: "Gutschrift",
        group_id: food.id
      })

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "hero-shopping-cart-mini"
      refute html =~ "--merchant-hue"
    end

    test "lists existing transactions", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "Stadtwerke", purpose: "Stromrechnung"})
      create_transaction(scope, %{payee: "Supermarkt", purpose: "Einkauf", amount: "-23.99"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#transactions")
      assert render(view) =~ "Stadtwerke"
      assert render(view) =~ "Supermarkt"
      assert render(view) =~ "Stromrechnung"
    end

    test "shows status badge and amount", %{conn: conn, scope: scope} do
      create_transaction(scope, %{status: "Gebucht", amount: "-42.50"})

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "Gebucht"
      assert html =~ "-42,50"
    end

    test "falls back to payer when payee is missing", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: nil, payer: "Arbeitgeber AG", amount: "2500.00"})

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "Arbeitgeber AG"
      assert html =~ "2.500,00"
    end

    test "shows the group on the category badge when transaction has a group", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Food & Dining")
      t = create_transaction(scope, %{group_id: group.id, payee: "Supermarkt"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#category-#{t.id}", "Food & Dining")
    end

    test "shows the uncategorized banner when transactions have no group", %{
      conn: conn,
      scope: scope
    } do
      create_transaction(scope, %{payee: "X"})
      create_transaction(scope, %{payee: "Y"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#uncategorized-banner", "2")
    end

    test "the uncategorized banner filters on transactions without a category", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      categorized = create_transaction(scope, %{group_id: group.id, payee: "Stadtwerke"})
      uncategorized = create_transaction(scope, %{payee: "Unbekannt"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#uncategorized-banner") |> render_click()

      assert_patch(view, ~p"/transactions?group_id=none&all=1")
      assert has_element?(view, "#transactions-#{uncategorized.id}")
      refute has_element?(view, "#transactions-#{categorized.id}")
      assert has_element?(view, "option[value='none'][selected]")
    end

    test "hides the uncategorized banner when every transaction has a group", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      create_transaction(scope, %{group_id: group.id})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      refute has_element?(view, "#uncategorized-banner")
    end

    test "updates the row live when a transaction_updated event is broadcast", %{
      conn: conn,
      scope: scope
    } do
      transaction = create_transaction(scope, %{payee: "Stadtwerke"})
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      refute has_element?(view, "#category-#{transaction.id}", "Versorger")

      {:ok, updated} = Transactions.assign_group(transaction, group)
      Transactions.broadcast(scope.user.id, {:transaction_updated, updated})

      assert has_element?(view, "#category-#{transaction.id}", "Versorger")
    end

    test "manually selecting a group from the dropdown assigns it to the transaction", %{
      conn: conn,
      scope: scope
    } do
      transaction = create_transaction(scope, %{payee: "Stadtwerke"})
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      # The select lives in the details column, which opens on a row click.
      refute has_element?(view, "#group-select-#{transaction.id}")

      open_details(view, transaction)

      view
      |> form("#set-group-form-#{transaction.id}", %{"group_id" => Integer.to_string(group.id)})
      |> render_change()

      assert has_element?(view, "#category-#{transaction.id}", "Versorger")
      assert has_element?(view, "#group-select-#{transaction.id} option[selected]", "Versorger")
    end
  end

  describe "Detailspalte" do
    test "shows a placeholder until a booking is opened", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "Stadtwerke"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#transaction-details", "Wähle eine Buchung")
      refute has_element?(view, "#close-details")
    end

    test "a row click opens the booking's details and highlights the row", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "Stadtwerke", purpose: "Strom Januar"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#transaction-details h2", "Stadtwerke")
      assert has_element?(view, "#transaction-details", "Strom Januar")
      assert has_element?(view, "#transaction-details", "M-12345")
      assert has_element?(view, "#transactions-#{t.id} > div[class*='accent-soft']")
    end

    test "opening another booking moves the highlight", %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{payee: "A"})
      b = create_transaction(scope, %{payee: "B"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, a)
      open_details(view, b)

      assert has_element?(view, "#transaction-details h2", "B")
      assert has_element?(view, "#transactions-#{b.id} > div[class*='accent-soft']")
      refute has_element?(view, "#transactions-#{a.id} > div[class*='accent-soft']")
    end

    test "closing the details returns to the placeholder", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Stadtwerke"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#close-details") |> render_click()

      assert has_element?(view, "#transaction-details", "Wähle eine Buchung")
      refute has_element?(view, "#transactions-#{t.id} > div[class*='accent-soft']")
    end

    test "rows carry their booking day for the day headings", %{conn: conn, scope: scope} do
      # A past year, so the heading carries the year regardless of today.
      t = create_transaction(scope, %{booking_date: ~D[2025-01-15], value_date: ~D[2025-01-15]})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#transactions[phx-hook=DayHeaders]")
      assert has_element?(view, "#transactions-#{t.id}[data-day='2025-01-15']")
      assert has_element?(view, "#transactions-#{t.id} .tx-day", "Mittwoch, 15. Januar 2025")
    end
  end

  describe "rule from a booking" do
    test "links to a new rule prefilled with the counterparty", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "toom.BM Baumarkt"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#rule-from-transaction", ~s(name:"toom.BM Baumarkt"))

      {:ok, _rule_view, html} =
        view |> element("#new-rule-#{t.id}") |> render_click() |> follow_redirect(conn)

      assert html =~ "Neue Regel"
    end

    test "links to a merchant assignment prefilled with the purpose", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "Musterbank AG", purpose: "TERMINAL 66123456"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      {:ok, merchant_view, _html} =
        view |> element("#assign-merchant-#{t.id}") |> render_click() |> follow_redirect(conn)

      assert has_element?(
               merchant_view,
               ~s(#assignment-form input[name="assignment[expression]"][value='purpose:"TERMINAL 66123456"'])
             )
    end

    test "falls back to the IBAN when the booking has no counterparty", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: nil, payer: nil})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#rule-from-transaction", "remote_account:DE89370400440532013000")
    end

    test "extending an existing rule opens it on the rules page", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Haushalt")

      {:ok, %{rule: rule}} =
        Transactions.create_rule(scope, %{
          "name" => "Haushalt",
          "group_id" => group.id,
          "expression" => "name:OBI"
        })

      t = create_transaction(scope, %{payee: "toom BM"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert {:error, {:live_redirect, %{to: to}}} =
               view
               |> element("#extend-rule-form-#{t.id}")
               |> render_submit(%{"rule_id" => to_string(rule.id)})

      assert to == ~p"/rules?#{%{extend: rule.id, term: ~s(name:"toom BM")}}"
    end
  end

  describe "Standard-Zeitraum (aktueller Monat)" do
    setup %{scope: scope} do
      today = Date.utc_today()

      current = create_transaction(scope, %{payee: "AKTUELL-AG", booking_date: today})

      last_month =
        create_transaction(scope, %{
          payee: "VORMONAT-AG",
          booking_date: today |> Date.beginning_of_month() |> Date.add(-1)
        })

      %{current: current, last_month: last_month}
    end

    test "hides bookings outside the current month", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/transactions")

      assert html =~ "AKTUELL-AG"
      refute html =~ "VORMONAT-AG"
    end

    test "names the active range instead of prefilling the date inputs", %{conn: conn} do
      today = Date.utc_today()
      {:ok, view, _html} = live(conn, ~p"/transactions")

      # Prefilling would make every phx-change submit the range as if chosen.
      assert has_element?(view, ~s|input[name="filter[from]"][value=""]|)
      assert has_element?(view, ~s|input[name="filter[to]"][value=""]|)

      hint = render(element(view, "#month-scope-hint"))
      assert hint =~ Calendar.strftime(Date.beginning_of_month(today), "%d.%m.%Y")
      assert hint =~ Calendar.strftime(Date.end_of_month(today), "%d.%m.%Y")
    end

    test "an explicitly chosen range is echoed back into the inputs", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?from=2026-02-01&to=2026-02-28")

      assert has_element?(view, ~s|input[name="filter[from]"][value="2026-02-01"]|)
      assert has_element?(view, ~s|input[name="filter[to]"][value="2026-02-28"]|)
      refute has_element?(view, "#month-scope-hint")
    end

    test "does not present itself as an active filter", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions")

      refute has_element?(view, "button", "Filter zurücksetzen")
      assert has_element?(view, "#show-all-periods")
    end

    test "?all=1 widens the view to the whole history", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "AKTUELL-AG"
      assert html =~ "VORMONAT-AG"
    end

    test "the escape-hatch link widens the view", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions")

      html = view |> element("#show-all-periods") |> render_click()

      assert html =~ "VORMONAT-AG"
      # Nothing left to widen, so the link is gone.
      refute has_element?(view, "#show-all-periods")
    end

    test "an explicit single bound is honored instead of the month", %{conn: conn} do
      # Only `from` given: the month default must not clamp the open end.
      {:ok, _view, html} = live(conn, ~p"/transactions?from=2020-01-01")

      assert html =~ "AKTUELL-AG"
      assert html =~ "VORMONAT-AG"
    end

    test "searching keeps the full range while ?all=1 is active", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      html =
        view
        |> form("#transaction-filter", filter: %{q: "VORMONAT"})
        |> render_change()

      # Without carrying `all` over, this would snap back to the current month
      # and find nothing.
      assert html =~ "VORMONAT-AG"
    end

    test "a search reaches past the current month", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions")
      refute render(view) =~ "VORMONAT-AG"

      html =
        view
        |> form("#transaction-filter", filter: %{q: "VORMONAT"})
        |> render_change()

      assert html =~ "VORMONAT-AG"
      assert has_element?(view, "#search-scope-hint")
      # No date restriction while searching, so there's nothing left to widen.
      refute has_element?(view, "#show-all-periods")
    end

    test "clearing the search returns to the current month", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?q=VORMONAT")
      assert render(view) =~ "VORMONAT-AG"

      html =
        view
        |> form("#transaction-filter", filter: %{q: ""})
        |> render_change()

      refute html =~ "VORMONAT-AG"
      assert html =~ "AKTUELL-AG"
      refute has_element?(view, "#search-scope-hint")
      assert has_element?(view, "#show-all-periods")
    end

    test "an explicit range still wins over a search", %{conn: conn, scope: scope} do
      _older =
        create_transaction(scope, %{payee: "GANZ-ALT-AG", booking_date: ~D[2020-05-05]})

      today = Date.utc_today()
      from = today |> Date.beginning_of_month() |> Date.to_iso8601()

      {:ok, _view, html} = live(conn, ~p"/transactions?q=AG&from=#{from}")

      # The user asked for both, so the range is not thrown away.
      assert html =~ "AKTUELL-AG"
      refute html =~ "VORMONAT-AG"
      refute html =~ "GANZ-ALT-AG"
    end

    test "searching does not leave the history open afterwards", %{conn: conn} do
      # Regression guard: search widens the range, but that must not be mistaken
      # for "?all=1" and carried over once the term is gone.
      {:ok, view, _html} = live(conn, ~p"/transactions")

      view |> form("#transaction-filter", filter: %{q: "VORMONAT"}) |> render_change()
      html = view |> form("#transaction-filter", filter: %{q: ""}) |> render_change()

      refute html =~ "VORMONAT-AG"
    end

    test "the export link carries the resolved month range", %{conn: conn} do
      today = Date.utc_today()
      {:ok, view, _html} = live(conn, ~p"/transactions")

      from = today |> Date.beginning_of_month() |> Date.to_iso8601()

      assert has_element?(view, ~s|a[href*="from=#{from}"]|)
    end
  end

  describe "Filter" do
    test "filters by group via URL params", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      _matching =
        create_transaction(scope, %{payee: "REWE-MARKT", purpose: "Einkauf", group_id: food.id})

      _other = create_transaction(scope, %{payee: "STADTWERKE-XYZ", purpose: "Energie"})

      {:ok, _view, html} = live(conn, ~p"/transactions?group_id=#{food.id}&all=1")

      assert html =~ "REWE-MARKT"
      refute html =~ "STADTWERKE-XYZ"
    end

    test "filters by from_date and to_date via URL params", %{conn: conn, scope: scope} do
      _too_early =
        create_transaction(scope, %{
          payee: "EarlyEntry",
          purpose: "x",
          booking_date: ~D[2026-01-01]
        })

      _in_range =
        create_transaction(scope, %{
          payee: "MiddleEntry",
          purpose: "x",
          booking_date: ~D[2026-02-15]
        })

      _too_late =
        create_transaction(scope, %{
          payee: "LateEntry",
          purpose: "x",
          booking_date: ~D[2026-03-31]
        })

      {:ok, _view, html} = live(conn, ~p"/transactions?from=2026-02-01&to=2026-02-28")

      assert html =~ "MiddleEntry"
      refute html =~ "EarlyEntry"
      refute html =~ "LateEntry"
    end

    test "selecting a category in the form patches the URL and updates the list", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      _matching =
        create_transaction(scope, %{payee: "REWE-MARKT", purpose: "Einkauf", group_id: food.id})

      _other = create_transaction(scope, %{payee: "STADTWERKE-XYZ", purpose: "Energie"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      assert render(view) =~ "STADTWERKE-XYZ"

      view
      |> form("#transaction-filter", %{"filter[group_id]" => Integer.to_string(food.id)})
      |> render_change()

      assert render(view) =~ "REWE-MARKT"
      refute render(view) =~ "STADTWERKE-XYZ"
    end

    test "export menu has Filter-aware hrefs for every format", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      {:ok, view, _html} =
        live(conn, ~p"/transactions?group_id=#{food.id}&q=edeka&from=2026-01-01")

      # The links must propagate the current filter to the export URL
      for format <- ~w(csv xlsx ofx mt940 camt053) do
        assert has_element?(view, ~s|#export-#{format}[href*="/transactions/export/#{format}?"]|)
        # Export must not replace the current page, so it opens a new tab
        assert has_element?(view, ~s|#export-#{format}[target="_blank"]|)
      end

      assert has_element?(view, ~s|a[href*="group_id=#{food.id}"]|)
      assert has_element?(view, ~s|a[href*="q=edeka"]|)
      assert has_element?(view, ~s|a[href*="from=2026-01-01"]|)
    end

    test "export menu on a clean view points to the export URLs without params", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      assert has_element?(view, ~s|#export-csv[href="/transactions/export/csv"]|)
    end

    test "clear_filter drops the category but keeps the current-month default", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      today = Date.utc_today()

      _matching =
        create_transaction(scope, %{
          payee: "REWE-MARKT",
          purpose: "Einkauf",
          group_id: food.id,
          booking_date: today
        })

      _other =
        create_transaction(scope, %{
          payee: "STADTWERKE-XYZ",
          purpose: "Energie",
          booking_date: today
        })

      _old = create_transaction(scope, %{payee: "ALT-AG", purpose: "Vorjahr"})

      {:ok, view, _html} = live(conn, ~p"/transactions?group_id=#{food.id}&all=1")
      refute render(view) =~ "STADTWERKE-XYZ"

      view |> element("button", "Filter zurücksetzen") |> render_click()

      html = render(view)
      # Category filter gone, so the other current-month booking reappears …
      assert html =~ "STADTWERKE-XYZ"
      assert html =~ "REWE-MARKT"
      # … but resetting lands on the default view, not on the full history.
      refute html =~ "ALT-AG"
    end

    test "PubSub update of a transaction outside the filter removes it from the view", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      {:ok, utilities} = Transactions.find_or_create_group(scope.user.id, "Versorger")

      transaction =
        create_transaction(scope, %{payee: "REWE-MARKT", purpose: "Einkauf", group_id: food.id})

      {:ok, view, _html} = live(conn, ~p"/transactions?group_id=#{food.id}&all=1")
      assert render(view) =~ "REWE-MARKT"

      # Move transaction out of the filtered group.
      {:ok, updated} = Transactions.assign_group(transaction, utilities)
      Transactions.broadcast(scope.user.id, {:transaction_updated, updated})

      refute render(view) =~ "REWE-MARKT"
    end
  end

  describe "Search" do
    test "typing in the search input filters by payee/purpose", %{conn: conn, scope: scope} do
      _hit = create_transaction(scope, %{payee: "Edeka Markt", purpose: "Einkauf 1"})
      _miss = create_transaction(scope, %{payee: "REWE", purpose: "Einkauf 2"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view
      |> form("#transaction-filter", %{"filter[q]" => "edeka"})
      |> render_change()

      assert render(view) =~ "Edeka Markt"
      refute render(view) =~ "REWE"
    end

    test "URL ?q=… pre-applies the search and pre-fills the input", %{conn: conn, scope: scope} do
      _hit = create_transaction(scope, %{payee: "Stadtwerke X", purpose: "Strom"})
      _miss = create_transaction(scope, %{payee: "Edeka", purpose: "Lebensmittel"})

      {:ok, view, html} = live(conn, ~p"/transactions?q=stadt&all=1")

      assert html =~ "Stadtwerke X"
      refute html =~ "Edeka"
      assert has_element?(view, "input[name='filter[q]'][value='stadt']")
    end

    test "clearing the search shows all transactions again", %{conn: conn, scope: scope} do
      _a = create_transaction(scope, %{payee: "Edeka", purpose: "Einkauf 1"})
      _b = create_transaction(scope, %{payee: "REWE", purpose: "Einkauf 2"})

      {:ok, view, _html} = live(conn, ~p"/transactions?q=edeka&all=1")
      refute render(view) =~ "REWE"

      view
      |> form("#transaction-filter", %{"filter[q]" => ""})
      |> render_change()

      assert render(view) =~ "REWE"
      assert render(view) =~ "Edeka"
    end
  end

  describe "search by counterparty" do
    test "the context menu offers the search only when there is a name", %{
      conn: conn,
      scope: scope
    } do
      named = create_transaction(scope, %{payee: "Telekom"})
      nameless = create_transaction(scope, %{payee: nil, payer: nil})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      open_context_menu(view, named)
      assert has_element?(view, "#ctx-search-counterparty", "Telekom")

      open_context_menu(view, nameless)
      assert has_element?(view, "#tx-context-menu")
      refute has_element?(view, "#ctx-search-counterparty")
    end

    test "the context menu search patches to the counterparty", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Telekom"})
      _other = create_transaction(scope, %{payee: "REWE"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-search-counterparty") |> render_click()

      assert_patch(view, ~p"/transactions?#{[q: "Telekom"]}")
      refute has_element?(view, "#tx-context-menu")
      refute render(view) =~ "REWE"
    end

    test "searches the whole history, keeps the account, drops other filters", %{
      conn: conn,
      scope: scope
    } do
      {:ok, account} = Accounts.create_account(scope, %{name: "Giro"})

      _old =
        create_transaction(scope, %{
          payee: "Telekom",
          booking_date: ~D[2024-03-01],
          account_id: account.id
        })

      _other = create_transaction(scope, %{payee: "REWE", account_id: account.id})

      {:ok, view, _html} =
        live(conn, ~p"/transactions?account_id=#{account.id}&tag=foo&from=2026-01-01")

      render_hook(view, "search_counterparty", %{"name" => "Telekom"})

      assert_patch(view, ~p"/transactions?#{[account_id: account.id, q: "Telekom"]}")
      assert render(view) =~ "Telekom"
      refute render(view) =~ "REWE"
    end

    test "the details column links to the counterparty search", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Telekom"})
      _other = create_transaction(scope, %{payee: "REWE"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_details(t) |> element("#search-counterparty") |> render_click()

      assert_patch(view, ~p"/transactions?#{[q: "Telekom"]}")
      refute render(view) =~ "REWE"
    end

    test "a blank name changes nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      render_hook(view, "search_counterparty", %{"name" => " "})

      refute_patched(view)
    end
  end

  describe "row context menu" do
    test "opens on right-click at the pointer and closes again", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, ~s|#transactions-#{t.id}[data-id="#{t.id}"]|)
      refute has_element?(view, "#tx-context-menu")

      open_context_menu(view, t)
      assert has_element?(view, ~s|#tx-context-menu[style*="left: 120px"][style*="top: 80px"]|)

      render_hook(view, "close_context_menu", %{})
      refute has_element?(view, "#tx-context-menu")
    end

    test "sets the category", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      t = create_transaction(scope, %{})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-group-#{group.id}") |> render_click()

      assert Transactions.get_transaction!(scope, t.id).group_id == group.id
      refute has_element?(view, "#tx-context-menu")
    end

    test "toggles the checked flag", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-toggle-checked") |> render_click()
      assert Transactions.get_transaction!(scope, t.id).checked

      view
      |> open_context_menu(t)
      |> element("#ctx-toggle-checked", "ungeprüft")
      |> render_click()

      refute Transactions.get_transaction!(scope, t.id).checked
    end

    test "opens the edit and split dialogs", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-edit") |> render_click()
      assert has_element?(view, "#transaction-modal")
      render_hook(view, "close_transaction_form", %{})

      view |> open_context_menu(t) |> element("#ctx-split") |> render_click()
      assert has_element?(view, "#split-modal")
    end

    test "offers no split for pending bookings", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{status: "Vorgemerkt"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      open_context_menu(view, t)
      assert has_element?(view, "#ctx-edit")
      refute has_element?(view, "#ctx-split")
    end

    test "searches the category over the whole history", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      t = create_transaction(scope, %{group_id: group.id})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-search-category") |> render_click()

      assert_patch(view, ~p"/transactions?#{[group_id: group.id, all: "1"]}")
      refute has_element?(view, "#tx-context-menu")
    end

    test "searches bookings with a similar amount", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{amount: "-42.50"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_context_menu(t) |> element("#ctx-search-amount") |> render_click()

      assert_patch(
        view,
        ~p"/transactions?#{[min_amount: "38.25", max_amount: "46.75", all: "1"]}"
      )
    end

    test "creates a new rule from the booking", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Telekom"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> open_context_menu(t) |> element("#ctx-new-rule") |> render_click()

      assert to =~ "/rules?"
      assert to =~ URI.encode_www_form(~s(name:"Telekom"))
    end

    test "extends an existing rule", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Haushalt")

      {:ok, %{rule: rule}} =
        Transactions.create_rule(scope, %{
          "name" => "Haushalt",
          "group_id" => group.id,
          "expression" => "name:OBI"
        })

      t = create_transaction(scope, %{payee: "toom BM"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert {:error, {:live_redirect, %{to: to}}} =
               view
               |> open_context_menu(t)
               |> element("#ctx-extend-rule-#{rule.id}")
               |> render_click()

      assert to == ~p"/rules?#{%{extend: rule.id, term: ~s(name:"toom BM")}}"
    end

    test "copies IBAN, amount and purpose", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      open_context_menu(view, t)
      assert has_element?(view, "#ctx-copy-amount")
      assert has_element?(view, "#ctx-copy-purpose")

      view |> element("#ctx-copy-iban") |> render_click()
      assert render(view) =~ "IBAN kopiert"
      refute has_element?(view, "#tx-context-menu")
    end

    test "offers only the safe actions for a split parent", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{amount: "-100.00"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> open_details(t) |> element("#split-#{t.id}") |> render_click()

      view
      |> form("#split-form", %{"split" => %{"amount" => "30"}})
      |> render_submit()

      open_context_menu(view, Transactions.get_transaction!(scope, t.id))
      assert has_element?(view, "#ctx-search-counterparty")
      refute has_element?(view, "#ctx-edit")
      refute has_element?(view, "#ctx-split")
      refute has_element?(view, "#ctx-toggle-checked")
      refute has_element?(view, "[id^=ctx-group-]")
    end

    test "acts on the whole selection when the row is part of it", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      a = create_transaction(scope, %{purpose: "a"})
      b = create_transaction(scope, %{purpose: "b"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()

      open_context_menu(view, a)
      assert has_element?(view, "#tx-context-menu", "2 Buchungen")
      refute has_element?(view, "#ctx-edit")

      view |> element("#ctx-bulk-group-#{group.id}") |> render_click()
      assert Transactions.get_transaction!(scope, a.id).group_id == group.id
      assert Transactions.get_transaction!(scope, b.id).group_id == group.id

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()
      view |> open_context_menu(b) |> element("#ctx-bulk-check") |> render_click()
      assert Transactions.get_transaction!(scope, a.id).checked
      assert Transactions.get_transaction!(scope, b.id).checked
      refute has_element?(view, "#tx-context-menu")
    end

    test "a row outside the selection gets the single-booking menu", %{
      conn: conn,
      scope: scope
    } do
      a = create_transaction(scope, %{purpose: "a"})
      b = create_transaction(scope, %{purpose: "b"})
      c = create_transaction(scope, %{purpose: "c"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()

      open_context_menu(view, c)
      assert has_element?(view, "#ctx-edit")
      refute has_element?(view, "#ctx-bulk-check")
    end
  end

  describe "Review-Banner (Sonstiges-Bucket)" do
    test "hidden when no Sonstiges group exists", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/subscriptions")
      refute has_element?(view, "#review-bucket-banner")
    end

    test "hidden when Sonstiges group exists but has no transactions", %{conn: conn, scope: scope} do
      {:ok, _} = Finance.Transactions.find_or_create_group(scope.user.id, "Sonstiges")

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      refute has_element?(view, "#review-bucket-banner")
    end

    test "visible with count when Sonstiges has transactions", %{conn: conn, scope: scope} do
      {:ok, group} = Finance.Transactions.find_or_create_group(scope.user.id, "Sonstiges")

      for i <- 1..3 do
        create_transaction(scope, %{group_id: group.id, payee: "X#{i}", purpose: "p#{i}"})
      end

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#review-bucket-banner")
      assert render(view) =~ "3 Buchungen in"
      assert render(view) =~ "Sonstiges"
    end

    test "the banner links to /transactions filtered to the Sonstiges group", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Finance.Transactions.find_or_create_group(scope.user.id, "Sonstiges")
      create_transaction(scope, %{group_id: group.id, payee: "X", purpose: "y"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, ~s|#review-bucket-banner[href*="group_id=#{group.id}"]|)
    end
  end

  describe "Tags" do
    test "details without tags offer to add some", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#edit-tags-#{t.id}", "Hinzufügen")
      refute has_element?(view, "#tag-form-#{t.id}")
    end

    test "details with tags render them as badges", %{conn: conn, scope: scope} do
      t =
        create_transaction(scope, %{payee: "X", purpose: "p1", tags: ["urlaub2026", "geschenk"]})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#transaction-details", "urlaub2026")
      assert has_element?(view, "#transaction-details", "geschenk")
    end

    test "save_tags persists a comma-separated string", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#edit-tags-#{t.id}") |> render_click()

      view
      |> form("#tag-form-#{t.id}", %{
        "transaction_id" => Integer.to_string(t.id),
        "tags" => "urlaub2026, geschenk"
      })
      |> render_submit()

      assert Transactions.get_transaction!(scope, t.id).tags == ["urlaub2026", "geschenk"]
    end

    test "filter by tag shows only matching rows", %{conn: conn, scope: scope} do
      _hit = create_transaction(scope, %{payee: "A", purpose: "p1", tags: ["urlaub2026"]})
      _miss = create_transaction(scope, %{payee: "B", purpose: "p2", tags: ["büro"]})

      {:ok, _view, html} = live(conn, ~p"/transactions?tag=urlaub2026&all=1")

      assert html =~ "urlaub2026"
      # B has tag "büro", not "urlaub2026" → should NOT appear
      refute html =~ "<span class=\"hidden\">B</span>"
    end

    test "tag filter hides rows whose tag list is empty (default)", %{conn: conn, scope: scope} do
      # Default tags is []; the row should not match the tag filter and must not crash.
      _untagged = create_transaction(scope, %{payee: "ZZZ-Untagged-Payee", purpose: "p"})

      {:ok, _view, html} = live(conn, ~p"/transactions?tag=anything&all=1")

      refute html =~ "ZZZ-Untagged-Payee"
    end
  end

  describe "Notes" do
    test "without a note, the details offer to add one", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#add-note-#{t.id}", "Hinzufügen")
      refute has_element?(view, "#note-form-#{t.id}")
    end

    test "with a note, the details show the note text and an edit link", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "X", purpose: "p1", notes: "Geschenk für Jonas"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#transaction-details", "Geschenk für Jonas")
      assert has_element?(view, "#edit-note-#{t.id}", "Bearbeiten")
    end

    test "clicking the add affordance opens the inline editor", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#add-note-#{t.id}") |> render_click()

      assert has_element?(view, "#note-form-#{t.id} textarea[name='notes']")
    end

    test "saving an empty editor stores a nil note (Ecto normalizes '')", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#add-note-#{t.id}") |> render_click()

      view
      |> form("#note-form-#{t.id}", %{
        "transaction_id" => Integer.to_string(t.id),
        "notes" => ""
      })
      |> render_submit()

      # Editor closes; reloaded tx has nil notes
      refute has_element?(view, "#note-form-#{t.id}")
      assert Transactions.get_transaction!(scope, t.id).notes == nil
    end

    test "saving a non-empty note persists it and closes the editor", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#add-note-#{t.id}") |> render_click()

      view
      |> form("#note-form-#{t.id}", %{
        "transaction_id" => Integer.to_string(t.id),
        "notes" => "Doppelte Belastung, Reklamation läuft"
      })
      |> render_submit()

      refute has_element?(view, "#note-form-#{t.id}")
      assert render(view) =~ "Doppelte Belastung, Reklamation läuft"

      assert Transactions.get_transaction!(scope, t.id).notes ==
               "Doppelte Belastung, Reklamation läuft"
    end

    test "Abbrechen closes the editor without persisting changes", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1", notes: "original"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#edit-note-#{t.id}") |> render_click()

      view |> element("#note-form-#{t.id} button", "Abbrechen") |> render_click()

      refute has_element?(view, "#note-form-#{t.id}")
      assert Transactions.get_transaction!(scope, t.id).notes == "original"
    end

    test "opening another booking closes an open note editor", %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{payee: "A", purpose: "p1"})
      b = create_transaction(scope, %{payee: "B", purpose: "p2"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, a)
      view |> element("#add-note-#{a.id}") |> render_click()
      assert has_element?(view, "#note-form-#{a.id}")

      open_details(view, b)

      refute has_element?(view, "#note-form-#{a.id}")
      refute has_element?(view, "#note-form-#{b.id}")
      assert has_element?(view, "#add-note-#{b.id}")
    end
  end

  describe "Währungen" do
    test "a single-currency list omits the currency sign", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "A", purpose: "p1", amount: "-42.50"})

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "-42,50"
      refute html =~ "-42,50 €"
    end

    test "mixed currencies show each row in its own currency", %{conn: conn, scope: scope} do
      {:ok, usd_account} =
        Finance.Accounts.create_account(scope, %{
          "name" => "Dollar",
          "currency" => "USD",
          "balance" => "0"
        })

      create_transaction(scope, %{payee: "Euro", purpose: "euro", amount: "-10.00"})

      create_transaction(scope, %{
        payee: "Dollar",
        purpose: "dollar",
        amount: "-20.00",
        account_id: usd_account.id
      })

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "-10,00 €"
      assert html =~ "-20,00 USD"
    end
  end

  describe "Splits" do
    test "split modal is hidden by default", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "A", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      refute has_element?(view, "#split-modal")
    end

    test "clicking the split button opens the modal pre-filled from the booking", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "Supermarkt", purpose: "Einkauf", amount: "-100.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      assert has_element?(view, "#split-modal")
      assert has_element?(view, "#split-modal form#split-form")
      assert has_element?(view, "#split-modal input[name='split[payee]'][value='Supermarkt']")
      assert has_element?(view, "#split-modal input[name='split[purpose]'][value='Einkauf']")
      assert render(view) =~ "Rest -100,00"
    end

    test "saving a split creates a part and keeps the remainder", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Food")
      t = create_transaction(scope, %{payee: "Supermarkt", purpose: "x", amount: "-100.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      view
      |> form("#split-form", %{
        "split" => %{"amount" => "70.00", "group_id" => Integer.to_string(food.id)}
      })
      |> render_submit()

      refute has_element?(view, "#split-modal")

      parent = Transactions.get_transaction!(scope, t.id)
      assert parent.splitted == 1
      assert [remainder, part] = Transactions.list_parts(parent)
      assert Decimal.equal?(part.amount, Decimal.new("-70.00"))
      assert part.group_id == food.id
      assert Decimal.equal?(remainder.amount, Decimal.new("-30.00"))
    end

    test "Nächster Split keeps the window open on the remainder", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Supermarkt", purpose: "x", amount: "-100.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      view
      |> form("#split-form", %{"split" => %{"amount" => "30.00"}})
      |> render_change()

      view |> element("#split-next") |> render_click()

      assert has_element?(view, "#split-modal")
      assert render(view) =~ "Rest -70,00"

      view
      |> form("#split-form", %{"split" => %{"amount" => "70.00"}})
      |> render_submit()

      refute has_element?(view, "#split-modal")

      parent = Transactions.get_transaction!(scope, t.id)
      assert length(Transactions.list_parts(parent)) == 2
    end

    test "an amount equal to the remainder closes without creating a split", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "Supermarkt", purpose: "x", amount: "-100.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      view
      |> form("#split-form", %{"split" => %{"amount" => "100.00"}})
      |> render_submit()

      refute has_element?(view, "#split-modal")
      assert Transactions.get_transaction!(scope, t.id).splitted == 0
    end

    test "zero, invalid and oversized amounts surface an inline error", %{
      conn: conn,
      scope: scope
    } do
      t = create_transaction(scope, %{payee: "X", purpose: "y", amount: "-100.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      view
      |> form("#split-form", %{"split" => %{"amount" => "0"}})
      |> render_submit()

      assert has_element?(view, "#split-modal")
      assert render(view) =~ "Betrag sollte nicht Null sein"

      view
      |> form("#split-form", %{"split" => %{"amount" => "150.00"}})
      |> render_submit()

      assert render(view) =~ "darf den verbleibenden Rest"

      view
      |> form("#split-form", %{"split" => %{"amount" => "abc"}})
      |> render_submit()

      assert render(view) =~ "gültigen Betrag"
    end

    test "pending bookings are refused with a hint", %{conn: conn, scope: scope} do
      t =
        create_transaction(scope, %{
          payee: "X",
          purpose: "y",
          amount: "-100.00",
          status: "PDNG"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      refute has_element?(view, "#split-modal")
      assert render(view) =~ "nur gebuchte Umsätze gesplittet"
    end

    test "the parent shows a split badge and an undo action; parts stay editable", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Food")
      t = create_transaction(scope, %{payee: "Supermarkt", purpose: "x", amount: "-100.00"})

      {:ok, _} = Transactions.split_transaction(t, %{"amount" => "70.00", "group_id" => food.id})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#split-parent-#{t.id}")
      refute has_element?(view, "#category-#{t.id}")

      open_details(view, t)
      assert has_element?(view, "#undo-split-#{t.id}")
      refute has_element?(view, "#group-select-#{t.id}")
      refute has_element?(view, "#split-#{t.id}")

      parent = Transactions.get_transaction!(scope, t.id)
      [part, _remainder] = Transactions.list_parts(parent)

      assert has_element?(view, "#category-#{part.id}")
      open_details(view, part)
      assert has_element?(view, "#group-select-#{part.id}")
      assert has_element?(view, "#split-#{part.id}")
    end

    test "undo merges the split back into the original booking", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "y", amount: "-100.00"})
      {:ok, _} = Transactions.split_transaction(t, %{"amount" => "40.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#undo-split-#{t.id}") |> render_click()

      refute has_element?(view, "#split-parent-#{t.id}")

      merged = Transactions.get_transaction!(scope, t.id)
      assert merged.splitted == 0
      assert Decimal.equal?(merged.amount, Decimal.new("-100.00"))
      assert Transactions.list_parts(merged) == []
    end

    test "VAT split detaches the tax portion", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "Shop", purpose: "Kauf", amount: "-119.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)
      view |> element("#split-#{t.id}") |> render_click()

      view |> element("#split-modal button", "19 % USt") |> render_click()

      refute has_element?(view, "#split-modal")

      parent = Transactions.get_transaction!(scope, t.id)
      [net, tax] = Transactions.list_parts(parent)
      assert Decimal.equal?(tax.amount, Decimal.new("-19.00"))
      assert tax.payee == "Shop (19% USt)"
      assert Decimal.equal?(net.amount, Decimal.new("-100.00"))
      assert net.payee == "Shop (Netto)"
    end
  end

  describe "Prüfhaken" do
    test "the check button toggles the checkmark", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{purpose: "Strom Januar"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, t)

      assert has_element?(view, "#check-#{t.id}[aria-pressed=false]")

      view |> element("#check-#{t.id}") |> render_click()
      assert Transactions.get_transaction!(scope, t.id).checked
      assert has_element?(view, "#check-#{t.id}[aria-pressed=true]")

      view |> element("#check-#{t.id}") |> render_click()
      refute Transactions.get_transaction!(scope, t.id).checked
    end

    test "the unchecked filter hides checked bookings and drops a row once checked",
         %{conn: conn, scope: scope} do
      open = create_transaction(scope, %{purpose: "offen"})
      done = create_transaction(scope, %{purpose: "erledigt"})
      {:ok, _} = Transactions.set_checked(scope, done, true)

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1&unchecked=1")

      assert has_element?(view, "#filter-unchecked[checked]")
      assert has_element?(view, "#transactions-#{open.id}")
      refute has_element?(view, "#transactions-#{done.id}")

      open_details(view, open)
      view |> element("#check-#{open.id}") |> render_click()
      refute has_element?(view, "#transactions-#{open.id}")
    end

    test "the filter checkbox switches the unchecked view on", %{conn: conn, scope: scope} do
      create_transaction(scope, %{purpose: "offen"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view
      |> form("#transaction-filter", %{"filter" => %{"unchecked" => "1"}})
      |> render_change()

      assert_patch(view, ~p"/transactions?all=1&unchecked=1")
    end

    test "shows the number of unchecked bookings as a link", %{conn: conn, scope: scope} do
      create_transaction(scope, %{purpose: "a"})
      create_transaction(scope, %{purpose: "b"})

      {:ok, view, _html} = live(conn, ~p"/transactions")

      assert has_element?(view, "#unchecked-count", "2")
    end

    test "bulk action marks the selection as checked and unchecked", %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{purpose: "a"})
      b = create_transaction(scope, %{purpose: "b"})
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()
      view |> element("#bulk-check") |> render_click()

      assert Transactions.get_transaction!(scope, a.id).checked
      assert Transactions.get_transaction!(scope, b.id).checked
      refute has_element?(view, "#bulk-action-bar")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#bulk-uncheck") |> render_click()
      refute Transactions.get_transaction!(scope, a.id).checked
    end
  end

  describe "Bulk-Kategorisierung" do
    test "the bulk-action bar is hidden when no transactions are selected", %{
      conn: conn,
      scope: scope
    } do
      create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      refute has_element?(view, "#bulk-action-bar")
    end

    test "ticking a checkbox shows the bulk-action bar with count 1", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view
      |> element("#select-#{t.id}")
      |> render_click()

      assert has_element?(view, "#bulk-action-bar")
      assert render(view) =~ "1 Buchung ausgewählt"
    end

    test "ticking multiple checkboxes updates the count", %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{payee: "A", purpose: "p1"})
      b = create_transaction(scope, %{payee: "B", purpose: "p2"})
      c = create_transaction(scope, %{payee: "C", purpose: "p3"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      for t <- [a, b, c] do
        view |> element("#select-#{t.id}") |> render_click()
      end

      assert render(view) =~ "3 Buchungen ausgewählt"
    end

    test "Auswahl aufheben clears the selection and hides the bar", %{conn: conn, scope: scope} do
      t = create_transaction(scope, %{payee: "X", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      view |> element("#select-#{t.id}") |> render_click()
      assert has_element?(view, "#bulk-action-bar")

      view |> element("button", "Auswahl aufheben") |> render_click()
      refute has_element?(view, "#bulk-action-bar")
    end

    test "Übernehmen moves all selected transactions to the chosen group", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      a = create_transaction(scope, %{payee: "A", purpose: "p1"})
      b = create_transaction(scope, %{payee: "B", purpose: "p2"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()

      view
      |> form("#bulk-apply-form", %{"bulk_group_id" => Integer.to_string(group.id)})
      |> render_submit()

      # Both rows now show the group as their category.
      assert has_element?(view, "#category-#{a.id}", "Lebensmittel")
      assert has_element?(view, "#category-#{b.id}", "Lebensmittel")

      # Selection got cleared.
      refute has_element?(view, "#bulk-action-bar")
    end

    test "Übernehmen has data-confirm when selection contains split transactions", %{
      conn: conn,
      scope: scope
    } do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Food")
      {:ok, drug} = Transactions.find_or_create_group(scope.user.id, "Drug")

      plain = create_transaction(scope, %{payee: "A", purpose: "p1"})
      split_tx = create_transaction(scope, %{payee: "B", purpose: "p2", amount: "-100.00"})

      {:ok, remainder} =
        Transactions.split_transaction(split_tx, %{"amount" => "60.00", "group_id" => food.id})

      {:ok, _} =
        Transactions.split_transaction(remainder, %{"amount" => "40.00", "group_id" => drug.id})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      # Selecting only the un-split transaction → no confirm on the bulk button
      view |> element("#select-#{plain.id}") |> render_click()
      refute has_element?(view, "#bulk-apply-form button[data-confirm]")

      # Adding the split tx → confirm dialog must appear
      view |> element("#select-#{split_tx.id}") |> render_click()
      assert has_element?(view, "#bulk-apply-form button[data-confirm]")
      assert render(view) =~ "1 Buchung ist Teil einer Splitbuchung"
    end

    test "Übernehmen has no data-confirm when nothing in the selection is split",
         %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{payee: "A", purpose: "p1"})
      b = create_transaction(scope, %{payee: "B", purpose: "p2"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view |> element("#select-#{a.id}") |> render_click()
      view |> element("#select-#{b.id}") |> render_click()

      # The submit button must not carry a data-confirm attribute
      refute has_element?(view, ~s|button[type='submit'][data-confirm]|)
    end

    test "Übernehmen without a chosen group shows a flash error", %{conn: conn, scope: scope} do
      a = create_transaction(scope, %{payee: "A", purpose: "p1"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      view |> element("#select-#{a.id}") |> render_click()

      view
      |> form("#bulk-apply-form", %{"bulk_group_id" => ""})
      |> render_submit()

      assert render(view) =~ "Kategorie wählen"
    end
  end

  describe "Umsätze anlegen und bearbeiten" do
    setup %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{name: "Bargeld", iban: "DE89370400440532013000"})

      %{account: account}
    end

    test "creates a transaction from the form", %{conn: conn, scope: scope, account: account} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      view |> element("#new-transaction") |> render_click()

      assert has_element?(view, "#transaction-modal")
      assert render(view) =~ "Umsatz hinzufügen"

      view
      |> form("#transaction-form",
        transaction: %{
          booking_date: "2026-02-01",
          amount: "-12.34",
          account_id: account.id,
          payee: "Bäckerei",
          purpose: "Brötchen",
          group_id: group.id,
          tags: "bar, frühstück",
          notes: "Mit Karte bezahlt"
        }
      )
      |> render_submit()

      refute has_element?(view, "#transaction-modal")
      assert render(view) =~ "Bäckerei"
      assert render(view) =~ "-12,34"

      [transaction] = Transactions.list_transactions(scope, group_id: group.id)
      assert transaction.account_id == account.id
      assert transaction.booking_date == ~D[2026-02-01]
      assert transaction.category_source == "manual"
      assert transaction.tags == ["bar", "frühstück"]
      assert transaction.notes == "Mit Karte bezahlt"
    end

    test "edits a transaction from the form", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      transaction = create_transaction(scope, %{payee: "Alt", purpose: "Alt", amount: "-10.00"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      open_details(view, transaction)
      view |> element("#edit-transaction-#{transaction.id}") |> render_click()

      assert has_element?(view, "#transaction-modal")
      assert has_element?(view, "#transaction-form input[name='transaction[payee]'][value='Alt']")

      view
      |> form("#transaction-form",
        transaction: %{
          payee: "Neu",
          purpose: "Korrigiert",
          amount: "-99.99",
          group_id: group.id
        }
      )
      |> render_submit()

      refute has_element?(view, "#transaction-modal")
      assert render(view) =~ "Neu"
      assert render(view) =~ "-99,99"

      updated = Transactions.get_transaction!(scope, transaction.id)
      assert updated.payee == "Neu"
      assert updated.purpose == "Korrigiert"
      assert updated.group_id == group.id
      assert updated.category_source == "manual"
    end

    test "keeps the form open when required fields are missing", %{
      conn: conn,
      scope: scope,
      account: account
    } do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
      view |> element("#new-transaction") |> render_click()

      view
      |> form("#transaction-form",
        transaction: %{booking_date: "2026-02-01", amount: "", account_id: account.id}
      )
      |> render_submit()

      assert has_element?(view, "#transaction-modal")
      assert has_element?(view, "#transaction-form")
      assert Transactions.list_transactions(scope, []) == []
    end
  end

  describe "account group, amount and status filters" do
    test "filters by account group", %{conn: conn, scope: scope} do
      {:ok, group} = Finance.AccountGroups.create(scope, %{name: "Gemeinsam"})

      {:ok, inside} =
        Accounts.create_account(scope, %{name: "Haushalt", account_group_id: group.id})

      {:ok, outside} = Accounts.create_account(scope, %{name: "Privat"})

      a = create_transaction(scope, %{account_id: inside.id, purpose: "drinnen"})
      b = create_transaction(scope, %{account_id: outside.id, purpose: "draußen"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view
      |> form("#transaction-filter", filter: %{account_group_id: group.id})
      |> render_change()

      assert has_element?(view, "#transactions-#{a.id}")
      refute has_element?(view, "#transactions-#{b.id}")
    end

    test "filters by absolute amount with German decimal input", %{conn: conn, scope: scope} do
      small = create_transaction(scope, %{amount: "-9.99", purpose: "klein"})
      large = create_transaction(scope, %{amount: "-1500.00", purpose: "groß"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      view
      |> form("#transaction-filter", filter: %{min_amount: "1.000,00"})
      |> render_change()

      assert has_element?(view, "#transactions-#{large.id}")
      refute has_element?(view, "#transactions-#{small.id}")
    end

    test "filters by booking status", %{conn: conn, scope: scope} do
      booked = create_transaction(scope, %{status: "BOOK", purpose: "gebucht"})
      pending = create_transaction(scope, %{status: "PDNG", purpose: "vorgemerkt"})

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1&status=pending")

      assert has_element?(view, "#filter-status option[value=pending][selected]")
      assert has_element?(view, "#transactions-#{pending.id}")
      refute has_element?(view, "#transactions-#{booked.id}")
    end

    test "the export link carries the new filters", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1&status=booked&min_amount=10")

      assert has_element?(view, "#export-csv[href*='status=booked'][href*='min_amount=10']")
    end
  end

  describe "paging" do
    # 55 bookings on distinct days, newest first: day 55 .. day 1.
    setup %{scope: scope} do
      transactions =
        for i <- 1..55 do
          create_transaction(scope, %{
            booking_date: Date.add(~D[2026-01-01], i),
            purpose: "Buchung #{i}"
          })
        end

      %{transactions: transactions}
    end

    test "loads 50 bookings first and the rest on load_more", %{
      conn: conn,
      transactions: transactions
    } do
      [oldest | _] = transactions
      newest = List.last(transactions)

      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      assert has_element?(view, "#transactions-#{newest.id}")
      refute has_element?(view, "#transactions-#{oldest.id}")
      assert has_element?(view, "#transactions[phx-viewport-bottom=load_more]")

      view |> element("#load-more") |> render_click()

      assert has_element?(view, "#transactions-#{oldest.id}")
      refute has_element?(view, "#load-more")
      refute has_element?(view, "#transactions[phx-viewport-bottom]")
    end

    test "live updates do not add rows beyond the loaded pages", %{
      conn: conn,
      scope: scope,
      transactions: [oldest | _]
    } do
      {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Versorger")
      {:ok, updated} = Transactions.assign_group(oldest, group)
      Transactions.broadcast(scope.user.id, {:transaction_updated, updated})

      refute has_element?(view, "#transactions-#{oldest.id}")
    end
  end
end
