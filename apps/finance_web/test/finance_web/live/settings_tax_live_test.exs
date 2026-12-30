defmodule FinanceWeb.SettingsTaxLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Depots
  alias Finance.DepotsFixtures
  alias Finance.Settings
  alias Finance.Tax

  setup :register_and_log_in_user

  test "the tax tab is reachable from the tab bar", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen")

    view |> element("#settings-tab-steuern") |> render_click()

    assert_patch(view, ~p"/einstellungen/steuern")
    assert has_element?(view, "#settings-steuern")
    assert has_element?(view, "#tax-exemption-orders")
    assert has_element?(view, "#tax-fund-classes")
  end

  test "maps categories to tax items", %{conn: conn, scope: scope} do
    {:ok, donations} = Finance.Transactions.find_or_create_group(scope.user.id, "Spenden")
    {:ok, food} = Finance.Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

    {:ok, view, _html} = live(conn, ~p"/einstellungen/steuern")
    assert has_element?(view, "#tax-item-form select[name='tax_item[#{donations.id}]']")

    view
    |> form("#tax-item-form", %{
      "tax_item" => %{to_string(donations.id) => "donations", to_string(food.id) => ""}
    })
    |> render_submit()

    assert has_element?(view, "#flash-info", "Steuerposten gespeichert")
    assert Finance.Repo.get!(Finance.TransactionGroup, donations.id).tax_item == "donations"
    assert Finance.Repo.get!(Finance.TransactionGroup, food.id).tax_item == nil

    assert has_element?(
             view,
             "#tax-item-form select[name='tax_item[#{donations.id}]'] option[value='donations'][selected]"
           )
  end

  test "saves joint assessment and church tax", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/einstellungen/steuern")

    view
    |> form("#settings-steuern", %{
      "user_setting" => %{"tax_joint" => "true", "church_tax" => "9"}
    })
    |> render_submit()

    assert %{joint: true, church_rate: rate} = Tax.settings(scope)
    assert Decimal.equal?(rate, "0.09")
    assert Settings.get_settings(scope).church_tax == "9"
  end

  test "saves Freistellungsaufträge and warns above the allowance", %{conn: conn, scope: scope} do
    comdirect = DepotsFixtures.depot_fixture(scope, %{name: "comdirect"})
    tr = DepotsFixtures.depot_fixture(scope, %{name: "Trade Republic"})

    {:ok, view, _html} = live(conn, ~p"/einstellungen/steuern")
    refute has_element?(view, "#exemption-warning")

    view
    |> form("#exemption-form", %{
      "exemption" => %{"depot_#{comdirect.id}" => "801", "depot_#{tr.id}" => "200"}
    })
    |> render_submit()

    assert Decimal.equal?(Depots.get_depot!(scope, comdirect.id).exemption_order_eur, "801")
    assert has_element?(view, "#exemption-warning")
  end

  test "rejects a Freistellungsauftrag above 2,000 EUR and keeps the old values",
       %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/einstellungen/steuern")

    html =
      view
      |> form("#exemption-form", %{"exemption" => %{"depot_#{depot.id}" => "2500"}})
      |> render_submit()

    assert html =~ "zwischen 0 und 2.000"
    assert Depots.get_depot!(scope, depot.id).exemption_order_eur == nil
  end

  test "lists held funds and saves their class", %{conn: conn, scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    DepotsFixtures.holding_fixture(depot, %{
      name: "iShares Core MSCI World",
      type: "ETF",
      isin: "IE00B4L5Y983"
    })

    # A share is not a fund and gets no class.
    DepotsFixtures.holding_fixture(depot, %{isin: "DE0007164600"})

    {:ok, view, _html} = live(conn, ~p"/einstellungen/steuern")

    assert has_element?(view, "#fund-class-form select[name='fund_class[IE00B4L5Y983]']")
    refute has_element?(view, "#fund-class-form select[name='fund_class[DE0007164600]']")

    view
    |> form("#fund-class-form", %{"fund_class" => %{"IE00B4L5Y983" => "mixed"}})
    |> render_submit()

    assert Tax.fund_classes(scope) == %{"IE00B4L5Y983" => "mixed"}
  end
end
