defmodule FinanceWeb.CategoryReportLiveTest do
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

  describe "Kategoriereport" do
    test "renders the header and only the category's bookings", %{conn: conn, scope: scope} do
      {:ok, food} =
        Transactions.create_group(scope, %{name: "Lebensmittel", budget_amount: "200.00"})

      {:ok, fun} = Transactions.create_group(scope, %{name: "Freizeit"})

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-25.50",
        payee: "Edeka",
        purpose: "Einkauf"
      })

      create_transaction(scope, %{
        group_id: fun.id,
        amount: "-9.00",
        payee: "Kino",
        purpose: "Film"
      })

      {:ok, _view, html} = live(conn, ~p"/reports/categories/#{food.id}")

      assert html =~ "Lebensmittel"
      assert html =~ "Kategoriebericht"
      assert html =~ "Edeka"
      refute html =~ "Kino"
      assert html =~ "25,50"
      assert html =~ "200,00"
    end

    test "draws monthly bars and the budget line", %{conn: conn, scope: scope} do
      {:ok, food} =
        Transactions.create_group(scope, %{name: "Lebensmittel", budget_amount: "200.00"})

      create_transaction(scope, %{group_id: food.id, amount: "-25.00"})

      {:ok, view, _html} = live(conn, ~p"/reports/categories/#{food.id}")

      month = Date.utc_today() |> Date.beginning_of_month() |> Date.to_iso8601()
      assert has_element?(view, "#category-chart g[data-month='#{month}'] rect", "Ausgaben")
      assert has_element?(view, "#category-budget-line[data-budget='200.0']")
    end

    test "draws a yearly budget as a monthly share", %{conn: conn, scope: scope} do
      {:ok, food} =
        Transactions.create_group(scope, %{
          name: "Versicherung",
          budget_amount: "1200.00",
          budget_interval: "yearly"
        })

      create_transaction(scope, %{group_id: food.id, amount: "-25.00"})

      {:ok, view, _html} = live(conn, ~p"/reports/categories/#{food.id}")

      assert has_element?(view, "#category-budget-line[data-budget='100.0']")
      assert render(view) =~ "Monatsanteil"
    end

    test "omits the budget line when the category has no limit", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.create_group(scope, %{name: "Lebensmittel"})
      create_transaction(scope, %{group_id: food.id, amount: "-25.00"})

      {:ok, view, _html} = live(conn, ~p"/reports/categories/#{food.id}")

      assert has_element?(view, "#category-chart rect")
      refute has_element?(view, "#category-budget-line")
    end

    test "filter form updates the period", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.create_group(scope, %{name: "Lebensmittel"})

      create_transaction(scope, %{
        group_id: food.id,
        amount: "-10.00",
        booking_date: ~D[2020-01-15],
        purpose: "alt"
      })

      {:ok, view, _html} = live(conn, ~p"/reports/categories/#{food.id}")
      # The 2020 booking lies outside the default range.
      refute has_element?(view, "#category-transactions", "alt")

      view
      |> form("#category-report-filter", %{"from" => "2020-01-01", "to" => "2020-01-31"})
      |> render_change()

      assert has_element?(view, "#category-transactions", "alt")
      assert has_element?(view, "#category-transactions", "10,00")
      assert render(view) =~ ~s(value="2020-01-01")
    end

    test "shows an empty state when the category has no bookings", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.create_group(scope, %{name: "Lebensmittel"})

      {:ok, _view, html} = live(conn, ~p"/reports/categories/#{food.id}")

      assert html =~ "Keine Buchungen"
      refute html =~ "category-chart"
    end

    test "redirects to the reports page for an invalid id", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/reports"}}} =
               live(conn, ~p"/reports/categories/abc")
    end
  end
end
