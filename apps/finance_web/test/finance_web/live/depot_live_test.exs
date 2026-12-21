defmodule FinanceWeb.DepotLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures

  setup :register_and_log_in_user

  # The PIN cache is global and user ids repeat after a sandbox rollback, so
  # PINs cached by an earlier test must not leak into this one.
  setup %{scope: scope} do
    Enum.each(
      Finance.Banking.BrokerLogin.providers(),
      &Finance.Banking.BrokerLogins.forget_pin(scope, &1)
    )
  end

  alias Finance.Depots
  alias Finance.DepotsFixtures

  test "shows empty state", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")
    assert has_element?(view, "div", "Noch keine Depots angelegt.")
  end

  test "offers the depot export as CSV and XLSX", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    assert has_element?(view, ~s|#depot-export-csv[href="/depots/export/csv"]|)
    assert has_element?(view, ~s|#depot-export-xlsx[href="/depots/export/xlsx"]|)
  end

  test "groups the refresh and broker actions into dropdowns", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    assert has_element?(view, "#depot-refresh-menu #refresh-prices-button")
    assert has_element?(view, "#depot-refresh-menu #refresh-fx-button")
    assert has_element?(view, "#depot-sync-menu #comdirect-sync-button")
    assert has_element?(view, "#depot-sync-menu #trade-republic-sync-button")
  end

  test "offers the FinTS depot sync for active FinTS connections", %{conn: conn, scope: scope} do
    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        status: "active",
        metadata: %{"profile" => "native"}
      })

    {:ok, _state} =
      %Finance.Banking.FinTSState{
        bank_connection_id: connection.id,
        bpd: %{"jobs" => %{"HKWPD" => true}}
      }
      |> Finance.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/depots")

    assert has_element?(view, "#depot-sync-menu #fints-depot-sync-#{connection.id}")
  end

  test "hides the FinTS depot sync when the bank disables HKWPD", %{conn: conn, scope: scope} do
    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        status: "active",
        metadata: %{"profile" => "native"}
      })

    {:ok, _state} =
      %Finance.Banking.FinTSState{
        bank_connection_id: connection.id,
        bpd: %{"jobs" => %{"HKWPD" => false}}
      }
      |> Finance.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/depots")

    refute has_element?(view, "#depot-sync-menu #fints-depot-sync-#{connection.id}")
  end

  test "shows the portfolio value curve", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope, %{name: "DKB Depot"})

    DepotsFixtures.holding_fixture(depot, %{
      name: "SAP",
      quantity: "10",
      current_price: "100",
      currency: "EUR"
    })

    {:ok, view, html} = live(conn, ~p"/depots")

    assert html =~ "Wertentwicklung"
    assert has_element?(view, "#portfolio-chart path[data-depot='Gesamt']")
    assert html =~ "1.000,00 €"

    view
    |> element("button[phx-value-days='30']")
    |> render_click()

    assert has_element?(view, "#portfolio-chart")
  end

  describe "Währungsumrechnung" do
    test "totals in EUR and names the rate used", %{conn: conn, scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "SAP",
        quantity: "10",
        current_price: "100",
        currency: "EUR"
      })

      DepotsFixtures.holding_fixture(depot, %{
        name: "Apple",
        quantity: "10",
        current_price: "200",
        currency: "USD",
        fx_rate_eur: "0.9"
      })

      {:ok, view, html} = live(conn, ~p"/depots")

      # 1.000 € + 1.800 € rather than the naive 3.000 €.
      assert html =~ "2.800,00 €"
      assert has_element?(view, "#fx-rates")
      assert render(element(view, "#fx-rates")) =~ "USD 0,9000"
      refute has_element?(view, "#fx-unconverted")

      # The row itself stays in its own currency.
      assert html =~ "2000.00 USD"
    end

    test "the FX button fixes a symbol-less provider position", %{conn: conn, scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "Nordea USD",
        symbol: nil,
        quantity: "10",
        current_price: "100",
        currency: "USD"
      })

      {:ok, view, html} = live(conn, ~p"/depots")

      # Excluded from the total to start with.
      assert has_element?(view, "#fx-unconverted")
      assert html =~ "0,00 €"

      html = view |> element("#refresh-fx-button") |> render_click()

      assert html =~ "Wechselkurse aktualisiert"
      refute has_element?(view, "#fx-unconverted")
      # 1.000 $ × 0,9
      assert render(view) =~ "900,00 €"
    end

    test "warns when a priced position has no rate", %{conn: conn, scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope)

      DepotsFixtures.holding_fixture(depot, %{
        name: "Exot",
        quantity: "1",
        current_price: "100",
        currency: "XYZ"
      })

      {:ok, view, _html} = live(conn, ~p"/depots")

      assert render(element(view, "#fx-unconverted")) =~ "XYZ"
      refute has_element?(view, "#fx-rates")
    end
  end

  test "creates a depot via the form", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#new-depot-button") |> render_click()
    assert has_element?(view, "#depot-form")

    view
    |> element("#depot-form-element")
    |> render_submit(%{"depot" => %{"name" => "Comdirect", "bank" => "Comdirect"}})

    assert [depot] = Depots.list_depots(scope)
    assert depot.name == "Comdirect"
    assert has_element?(view, "#depot-card-#{depot.id}")
  end

  test "adds a holding to a depot", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#depot-card-#{depot.id} button", "+ Position") |> render_click()
    assert has_element?(view, "#holding-form")

    view
    |> element("#holding-form-element")
    |> render_submit(%{
      "holding" => %{
        "name" => "SAP SE",
        "type" => "Aktie",
        "symbol" => "SAP.DE",
        "wkn" => "716460",
        "market" => "XETRA",
        "nominal" => "10000",
        "purchase_date" => "2024-05-02",
        "quantity" => "10",
        "currency" => "EUR"
      }
    })

    depot = Depots.get_depot!(scope, depot.id) |> Finance.Repo.preload(:holdings)
    assert [holding] = depot.holdings
    assert holding.name == "SAP SE"
    assert holding.wkn == "716460"
    assert holding.market == "XETRA"
    assert Decimal.equal?(holding.nominal, Decimal.new("10000"))
    assert holding.purchase_date == ~D[2024-05-02]
    assert has_element?(view, "#holding-row-#{holding.id}")
  end

  test "shows WKN, nominal, profit and purchase date on the position", %{
    conn: conn,
    scope: scope
  } do
    depot = DepotsFixtures.depot_fixture(scope)

    holding =
      DepotsFixtures.holding_fixture(depot, %{
        name: "SAP SE",
        wkn: "716460",
        market: "XETRA",
        quantity: "10",
        nominal: "10000",
        purchase_price: "100",
        purchase_date: "2024-05-02",
        current_price: "150"
      })

    {:ok, view, _html} = live(conn, ~p"/depots")

    assert has_element?(view, "#holding-row-#{holding.id}", "716460")
    assert has_element?(view, "#holding-row-#{holding.id}", "XETRA")
    assert has_element?(view, "#holding-row-#{holding.id}", "Nominal 10.000,00 €")
    assert has_element?(view, "#holding-row-#{holding.id}", "500,00 €")
    assert has_element?(view, "#holding-row-#{holding.id}", "+50,0 %")
    assert has_element?(view, "#holding-row-#{holding.id}", "seit 02.05.2024")
  end

  test "refresh prices updates the displayed value (stubbed source)", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    holding =
      DepotsFixtures.holding_fixture(depot, %{name: "SAP SE", symbol: "SAP.DE", quantity: "2"})

    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#refresh-prices-button") |> render_click()

    # Stub returns 100.00 → 2 × 100 = 200,00 €
    assert render(view) =~ "200,00 €"
    assert Depots.get_holding!(scope, holding.id).price_updated_at
  end

  test "draws an allocation segment when holdings are priced", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)
    DepotsFixtures.holding_fixture(depot, %{name: "SAP SE", quantity: "1", current_price: "100"})

    {:ok, view, _html} = live(conn, ~p"/depots")

    assert has_element?(view, "#allocation-chart circle[data-label='Aktie']")
    assert has_element?(view, "#allocation", "100 %")
  end

  test "comdirect sync flow imports positions (stubbed source)", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#comdirect-sync-button") |> render_click()
    assert has_element?(view, "#comdirect-form")

    view
    |> element("#comdirect-form")
    |> render_submit(%{"zugangsnummer" => "12345678", "pin" => "0000"})

    # Step 2: enter the mobileTAN from the SMS.
    assert has_element?(view, "#comdirect-tan-form")

    view |> element("#comdirect-tan-form") |> render_submit(%{"tan" => "123456"})

    assert [depot] = Depots.list_depots(scope)
    assert depot.external_id == "DEPOT1"
    # Depot sync never touches accounts; those are synced on /accounts.
    assert Finance.Accounts.list_accounts(scope) == []
    assert has_element?(view, "#depot-card-#{depot.id}")
    refute has_element?(view, "#comdirect-flow")
  end

  test "comdirect login error keeps the login form open", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#comdirect-sync-button") |> render_click()

    view
    |> element("#comdirect-form")
    |> render_submit(%{"zugangsnummer" => "FAIL", "pin" => "0000"})

    assert has_element?(view, "#comdirect-form")
    refute has_element?(view, "#comdirect-complete-button")
  end

  test "comdirect remembers the access number and PIN for the next sync", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#comdirect-sync-button") |> render_click()
    refute has_element?(view, "#comdirect-forget-pin")

    view
    |> element("#comdirect-form")
    |> render_submit(%{"zugangsnummer" => "12345678", "pin" => "0000"})

    view |> element("#comdirect-tan-form") |> render_submit(%{"tan" => "123456"})

    # The next sync is prefilled and logs in with the cached PIN.
    {:ok, view, _html} = live(conn, ~p"/depots")
    view |> element("#comdirect-sync-button") |> render_click()
    assert has_element?(view, ~s|#comdirect-form input[name="zugangsnummer"][value="12345678"]|)
    assert has_element?(view, "#comdirect-forget-pin")

    view
    |> element("#comdirect-form")
    |> render_submit(%{"zugangsnummer" => "12345678", "pin" => ""})

    assert has_element?(view, "#comdirect-tan-form")
  end

  test "comdirect forgets the cached PIN on request and after a failed login", %{
    conn: conn,
    scope: scope
  } do
    :ok = Finance.Banking.BrokerLogins.remember(scope, "comdirect", "12345678", "0000")
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#comdirect-sync-button") |> render_click()
    view |> element("#comdirect-forget-pin") |> render_click()

    refute has_element?(view, "#comdirect-forget-pin")
    refute Finance.Banking.BrokerLogins.pin_cached?(scope, "comdirect")

    :ok = Finance.Banking.BrokerLogins.remember(scope, "comdirect", "FAIL", "0000")
    view |> element("#comdirect-form") |> render_submit(%{"zugangsnummer" => "FAIL", "pin" => ""})

    assert has_element?(view, "#comdirect-form")
    refute Finance.Banking.BrokerLogins.pin_cached?(scope, "comdirect")
  end

  test "trade republic sync flow imports positions (stubbed source)", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#trade-republic-sync-button") |> render_click()
    assert has_element?(view, "#trade-republic-form")

    view
    |> element("#trade-republic-form")
    |> render_submit(%{"phone" => "+491701234567", "pin" => "1234"})

    # Step 2: the push is approved in the Trade Republic app.
    assert has_element?(view, "#trade-republic-approval-form")

    view
    |> element("#trade-republic-approval-form")
    |> render_submit(%{"code" => ""})

    assert [depot] = Depots.list_depots(scope)
    assert depot.external_id == "TR-DEPOT1"
    # Depot sync never touches accounts; those are synced on /accounts.
    assert Finance.Accounts.list_accounts(scope) == []
    assert has_element?(view, "#depot-card-#{depot.id}")
    refute has_element?(view, "#trade-republic-flow")
  end

  test "trade republic login error keeps the login form open", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#trade-republic-sync-button") |> render_click()

    view
    |> element("#trade-republic-form")
    |> render_submit(%{"phone" => "FAIL", "pin" => "1234"})

    assert has_element?(view, "#trade-republic-form")
    refute has_element?(view, "#trade-republic-complete-button")
  end

  test "deletes a holding", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)
    holding = DepotsFixtures.holding_fixture(depot)

    {:ok, view, _html} = live(conn, ~p"/depots")

    view |> element("#holding-row-#{holding.id} button", "Löschen") |> render_click()

    refute has_element?(view, "#holding-row-#{holding.id}")
  end
end
