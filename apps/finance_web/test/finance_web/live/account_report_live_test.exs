defmodule FinanceWeb.AccountReportLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.TransactionsFixtures

  alias Finance.Accounts

  setup %{conn: conn} do
    user = Finance.AccountsFixtures.user_fixture()
    scope = Finance.Accounts.Scope.for_user(user)
    conn = log_in_user(conn, user)

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "DKB Giro",
        "iban" => "DE54500105173424724776",
        "balance" => "1000",
        "balance_date" => "2026-01-15"
      })

    transaction_fixture(scope, %{
      account_id: account.id,
      booking_date: ~D[2026-01-20],
      amount: "-50.00",
      purpose: "Einkauf"
    })

    {:ok, conn: conn, scope: scope, account: account}
  end

  test "renders the balance report", %{conn: conn, account: account} do
    {:ok, view, html} = live(conn, ~p"/reports/accounts")

    assert html =~ "Kontostände"
    assert html =~ "Saldenkurve"
    assert has_element?(view, "#balance-filter")
    assert has_element?(view, "#balance-table")
    assert has_element?(view, "#balance-row-#{account.id}")
    assert has_element?(view, "#balance-chart path[data-account='DKB Giro']")
    assert html =~ "DKB Giro"
  end

  test "filters the report", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/reports/accounts")

    html =
      render_submit(view, "filter", %{
        "from" => "2026-01-01",
        "to" => "2026-01-31"
      })

    assert html =~ "Kontostände"
    assert has_element?(view, "#balance-table")
  end

  test "applies a preset range", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/reports/accounts")

    view
    |> element("button[phx-value-days='30']")
    |> render_click()

    assert has_element?(view, "#balance-table")
  end

  describe "calibration" do
    test "a support point changes the closing balance and can be deleted",
         %{conn: conn, scope: scope, account: account} do
      {:ok, view, _html} = live(conn, ~p"/reports/accounts")

      view
      |> form("#balance-filter", %{"from" => "2026-01-01", "to" => "2026-01-31"})
      |> render_submit()

      assert view |> element("#balance-row-#{account.id}") |> render() =~ "950,00"

      view
      |> form("#calibration-form",
        balance_calibration: %{account_id: account.id, date: "2026-01-25", balance: "1.200,00"}
      )
      |> render_submit()

      [calibration] = Finance.Reports.list_calibrations(scope)
      assert Decimal.equal?(calibration.balance, "1200")
      assert has_element?(view, "#calibration-#{calibration.id}")
      assert view |> element("#balance-row-#{account.id}") |> render() =~ "1.200,00"

      view |> element("#delete-calibration-#{calibration.id}") |> render_click()

      refute has_element?(view, "#calibration-#{calibration.id}")
      assert view |> element("#balance-row-#{account.id}") |> render() =~ "950,00"
    end

    test "rejects a second support point on the same day", %{conn: conn, account: account} do
      {:ok, view, _html} = live(conn, ~p"/reports/accounts")
      attrs = %{account_id: account.id, date: "2026-01-25", balance: "1"}

      view |> form("#calibration-form", balance_calibration: attrs) |> render_submit()
      html = view |> form("#calibration-form", balance_calibration: attrs) |> render_submit()

      assert html =~ "schon einen Stützpunkt"
    end
  end
end
