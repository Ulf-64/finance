defmodule FinanceWeb.DashboardLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.TransactionsFixtures

  alias Finance.Accounts

  setup %{conn: conn} do
    user = Finance.AccountsFixtures.user_fixture()
    scope = Finance.Accounts.Scope.for_user(user)

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "DKB Giro",
        "iban" => "DE54500105173424724776",
        "balance" => "1000"
      })

    transaction =
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-01-20],
        amount: "-50.00",
        payee: "REWE",
        purpose: "Einkauf"
      })

    {:ok, conn: log_in_user(conn, user), scope: scope, account: account, transaction: transaction}
  end

  test "shows the application version in the navigation", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    version = to_string(Application.spec(:finance_web, :vsn))

    assert view |> element("#app-version") |> render() =~ "v#{version}"
  end

  test "groups the accounts like /accounts, without edit controls", %{conn: conn, scope: scope} do
    {:ok, privat} = Finance.AccountGroups.create(scope, %{"name" => "Privat"})

    {:ok, tagesgeld} =
      Accounts.create_account(scope, %{
        name: "Tagesgeld",
        iban: "DE02120300000000202051",
        balance: "500.00",
        account_group_id: privat.id
      })

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#dashboard-account-group-#{privat.id}", "500,00 €")
    assert has_element?(view, "#dashboard-account-#{tagesgeld.id}[style*='1.25rem']")
    refute has_element?(view, "#dashboard-accounts [phx-click='edit_group']")
    refute has_element?(view, "#dashboard-accounts [phx-click='delete_group']")
  end

  test "collapsing a group hides its accounts and is shared with /accounts", %{
    conn: conn,
    scope: scope
  } do
    {:ok, privat} = Finance.AccountGroups.create(scope, %{"name" => "Privat"})

    {:ok, tagesgeld} =
      Accounts.create_account(scope, %{
        name: "Tagesgeld",
        iban: "DE02120300000000202051",
        balance: "500.00",
        account_group_id: privat.id
      })

    {:ok, view, _html} = live(conn, ~p"/dashboard")
    view |> element("#dashboard-toggle-group-#{privat.id}") |> render_click()

    refute has_element?(view, "#dashboard-account-#{tagesgeld.id}")
    assert has_element?(view, "#dashboard-toggle-group-#{privat.id}[aria-expanded='false']")
    refute Finance.AccountGroups.get!(scope, privat.id).expanded

    # The state survives a reload and applies to /accounts as well.
    {:ok, view, _html} = live(conn, ~p"/dashboard")
    refute has_element?(view, "#dashboard-account-#{tagesgeld.id}")

    {:ok, accounts_view, _html} = live(conn, ~p"/accounts")
    refute has_element?(accounts_view, "#account-row-#{tagesgeld.id}")
  end

  test "renders the dashboard", %{conn: conn, account: account, transaction: transaction} do
    {:ok, view, html} = live(conn, ~p"/dashboard")

    assert html =~ "Übersicht"
    assert html =~ "Gesamtvermögen"
    assert html =~ "Letzte Buchungen"
    assert has_element?(view, "#dashboard-account-#{account.id}")
    assert has_element?(view, "#dashboard-transaction-#{transaction.id}")
    assert html =~ "DKB Giro"
    assert html =~ "REWE"
  end

  test "shows the details of a recent booking instead of the edit dialog", %{
    conn: conn,
    transaction: transaction
  } do
    {:ok, view, _html} = live(conn, ~p"/dashboard")
    refute has_element?(view, "#transaction-details")

    view |> element("#show-dashboard-transaction-#{transaction.id}") |> render_click()

    assert has_element?(view, "#transaction-details h2", "REWE")
    assert has_element?(view, "#transaction-details dd", "DKB Giro")
    assert has_element?(view, "#transaction-details dd", "Einkauf")
    refute has_element?(view, "#transaction-modal")

    view |> element("#transaction-details button[aria-label='Schließen']") |> render_click()

    refute has_element?(view, "#transaction-details")
  end

  test "changes the category right in the details", %{
    conn: conn,
    scope: scope,
    transaction: transaction
  } do
    group = group_fixture(scope, "Lebensmittel")

    {:ok, view, _html} = live(conn, ~p"/dashboard")
    view |> element("#show-dashboard-transaction-#{transaction.id}") |> render_click()

    view
    |> form("#transaction-details-group-form", %{
      transaction_id: transaction.id,
      group_id: group.id
    })
    |> render_change()

    assert has_element?(view, "#transaction-details-group option[selected]", "Lebensmittel")
    assert Finance.Transactions.get_transaction!(scope, transaction.id).group_id == group.id
  end

  test "edits a recent booking from its details", %{
    conn: conn,
    scope: scope,
    transaction: transaction
  } do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    view |> element("#show-dashboard-transaction-#{transaction.id}") |> render_click()
    view |> element("#edit-dashboard-transaction") |> render_click()

    refute has_element?(view, "#transaction-details")
    assert has_element?(view, "#transaction-modal")
    assert has_element?(view, "#transaction-form input[name='transaction[payee]'][value='REWE']")

    view
    |> form("#transaction-form", transaction: %{payee: "EDEKA", amount: "-42.00"})
    |> render_submit()

    refute has_element?(view, "#transaction-modal")
    assert has_element?(view, "#dashboard-transaction-#{transaction.id}", "EDEKA")

    updated = Finance.Transactions.get_transaction!(scope, transaction.id)
    assert updated.payee == "EDEKA"
    assert Decimal.equal?(updated.amount, Decimal.new("-42.00"))
  end

  test "closes the transaction dialog without saving", %{conn: conn, transaction: transaction} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    view |> element("#show-dashboard-transaction-#{transaction.id}") |> render_click()
    view |> element("#edit-dashboard-transaction") |> render_click()
    view |> element("#transaction-modal button[aria-label='Schließen']") |> render_click()

    refute has_element?(view, "#transaction-modal")
  end

  test "shows the merchant icon for each recent booking", %{conn: conn, transaction: transaction} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    # No stored logo yet, so the merchant monogram is shown.
    assert has_element?(view, "#dashboard-transaction-#{transaction.id} .merchant-avatar", "RE")
  end

  test "shows the stored bank logo on the account tile", %{
    conn: conn,
    scope: scope,
    account: account
  } do
    {:ok, _} = Accounts.update_account(account, %{"bank" => "Deutsche Kreditbank (DKB)"})

    {:ok, view, _html} = live(conn, ~p"/dashboard")
    tile = "#dashboard-account-#{account.id}"

    # Without a stored logo the bank's initial is shown.
    assert has_element?(view, "#{tile} .merchant-avatar", "D")

    {:ok, _} =
      Finance.Merchants.store_upload(
        scope,
        "bank:deutsche kreditbank (dkb)",
        Finance.Merchants.IconSourceStub.png(),
        "image/png"
      )

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#{tile} img[src^='/merchants/bank%3Adeutsche']")
    refute has_element?(view, "#{tile} .merchant-avatar")
  end

  test "renders the sidebar navigation grouped by intent", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    sidebar = "#app-sidebar"

    for {label, path} <- [
          {"Übersicht", "/dashboard"},
          {"Transaktionen", "/transactions"},
          {"Konten", "/accounts"},
          {"Kontoauszüge", "/statements"},
          {"Liquidität", "/liquiditaet"},
          {"Auswertungen", "/reports"},
          {"Einstellungen", "/einstellungen"}
        ] do
      assert has_element?(view, "#{sidebar} a[href='#{path}']", label)
    end

    # The current page is marked for assistive technology.
    assert has_element?(view, "#{sidebar} a[aria-current='page'][href='/dashboard']")
    assert has_element?(view, "#{sidebar} a[href='/users/log-out'][data-method='delete']")
    # The mobile menu offers the same entries.
    assert has_element?(view, "#app-mobile-sidebar a[href='/transactions']")
  end

  test "renders empty states for a new user", %{conn: _conn} do
    user = Finance.AccountsFixtures.user_fixture()
    conn = log_in_user(Phoenix.ConnTest.build_conn(), user)

    {:ok, _view, html} = live(conn, ~p"/dashboard")

    assert html =~ "Noch keine Konten angelegt"
    assert html =~ "Noch keine Depots angelegt"
    assert html =~ "Noch keine Buchungen"
  end

  test "shows the wealth, the month so far and the forecast", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#dashboard-wealth", "Gesamtvermögen")
    assert has_element?(view, "#dashboard-liquidity-chart svg path")
    assert has_element?(view, "#dashboard-month")
    assert has_element?(view, "#dashboard-liquidity", "Tiefster Stand")
    assert has_element?(view, "#dashboard-upcoming")
  end

  test "shows other currencies in small type below the euro totals", %{
    conn: conn,
    scope: scope
  } do
    refute has_element?(elem(live(conn, ~p"/dashboard"), 1), "#dashboard-wealth-other")

    {:ok, _} =
      Accounts.create_account(scope, %{name: "Dollar", balance: "50.00", currency: "USD"})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    hero = view |> element("#dashboard-wealth p.text-5xl") |> render()
    assert hero =~ ",00 €"
    refute hero =~ "USD"
    assert view |> element("#dashboard-wealth-other") |> render() =~ "50,00 USD"
    assert view |> element("#dashboard-cash-other") |> render() =~ "50,00 USD"
  end

  test "warns when the coming weeks drop below the reserve", %{conn: conn, scope: scope} do
    today = Date.utc_today()

    for months_back <- 3..1//-1 do
      transaction_fixture(scope, %{
        booking_date: Date.shift(today, month: -months_back),
        payee: "Vermieter",
        amount: "-2000.00",
        purpose: "Miete #{months_back}"
      })
    end

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#dashboard-alerts")
    html = view |> element("#dashboard-alerts") |> render()
    assert html =~ "Liquidität fällt"
    assert html =~ "Reserve"
  end

  test "shows when the banks were fetched last", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")
    # Without any fetch there is nothing to tell.
    refute has_element?(view, "#dashboard-last-sync")

    scope
    |> Finance.BankingFixtures.bank_connection_fixture()
    |> Ecto.Changeset.change(
      last_synced_at: DateTime.add(DateTime.utc_now(:second), -12, :minute)
    )
    |> Finance.Repo.update!()

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#dashboard-last-sync[href='/accounts']", "vor 12 Min.")
  end

  describe "month-end balance" do
    test "shows the expected balance on the last day of the month", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/dashboard")

      card = view |> element("#dashboard-month-end") |> render()
      assert card =~ "Ende des Monats"
      assert card =~ "#{Date.end_of_month(Date.utc_today()).day}."
      assert has_element?(view, ~s|#dashboard-month-end[href="/liquiditaet"]|)
      refute has_element?(view, "#dashboard-month-end .text-\\[var\\(--negative\\)\\]")
    end

    test "turns red when the month ends below the reserve", %{conn: conn, scope: scope} do
      {:ok, _} =
        scope
        |> Finance.Notifications.get_settings()
        |> Finance.Notifications.update_settings(%{liquidity_threshold: "5000"})

      {:ok, view, _html} = live(conn, ~p"/dashboard")

      assert has_element?(view, "#dashboard-month-end .text-\\[var\\(--negative\\)\\]")
    end
  end

  describe "net worth history" do
    test "shows the chart once the history has loaded", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/dashboard")
      render_async(view)

      assert has_element?(view, "#net-worth-chart")
      assert has_element?(view, "#net-worth-range-1y[aria-pressed=true]")
      refute has_element?(view, "#net-worth-depots-since")
    end

    test "switches the range", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/dashboard")
      render_async(view)

      view |> element("#net-worth-range-max") |> render_click()

      assert has_element?(view, "#net-worth-range-max[aria-pressed=true]")
      assert has_element?(view, "#net-worth-range-1y[aria-pressed=false]")
      assert has_element?(view, "#net-worth-chart")
    end

    test "notes when depot values start after the chart does", %{conn: conn, scope: scope} do
      depot = Finance.DepotsFixtures.depot_fixture(scope)

      %Finance.DepotValueSnapshot{depot_id: depot.id}
      |> Finance.DepotValueSnapshot.changeset(%{
        date: Date.add(Date.utc_today(), -3),
        value_eur: Decimal.new("500")
      })
      |> Finance.Repo.insert!()

      {:ok, view, _html} = live(conn, ~p"/dashboard")
      render_async(view)

      assert has_element?(view, "#net-worth-depots-since")
    end

    test "names currencies converted at today's rate", %{conn: conn, scope: scope} do
      {:ok, _} =
        Accounts.create_account(scope, %{name: "Dollar", balance: "50.00", currency: "USD"})

      {:ok, view, _html} = live(conn, ~p"/dashboard")
      render_async(view)

      assert view |> element("#net-worth-converted") |> render() =~ "USD"
    end

    test "explains when there is too little data", %{conn: conn} do
      user = Finance.AccountsFixtures.user_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/dashboard")
      render_async(view)

      assert has_element?(view, "#net-worth-empty")
      refute has_element?(view, "#net-worth-chart")
    end
  end
end
