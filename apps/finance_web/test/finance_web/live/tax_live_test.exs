defmodule FinanceWeb.TaxLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.DepotsFixtures
  alias Finance.Tax.Deductions
  alias Finance.Trades
  alias Finance.TransactionsFixtures

  setup :register_and_log_in_user

  defp trade(attrs) do
    Enum.into(attrs, %{
      isin: "DE0007164600",
      name: "SAP SE",
      asset_class: "share",
      side: "buy",
      quantity: "10",
      price: "100",
      currency: "EUR",
      fees: "0",
      fx_rate_eur: "1",
      source: "comdirect"
    })
  end

  defp text(view, selector), do: view |> element(selector) |> render()

  setup %{scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    {:ok, 4} =
      Trades.upsert_trades(depot, [
        trade(external_id: "b1", executed_at: ~U[2024-02-01 10:00:00Z]),
        # 2024: loss of 500 on shares, carried forward.
        trade(
          external_id: "s1",
          side: "sell",
          quantity: "5",
          price: "0",
          executed_at: ~U[2024-06-01 10:00:00Z]
        ),
        trade(external_id: "b2", quantity: "20", executed_at: ~U[2025-01-10 10:00:00Z]),
        # 2025: 25 units sold at 200: 5 + 20 from the lots at 100 → gain 2,500.
        trade(
          external_id: "s2",
          side: "sell",
          quantity: "25",
          price: "200",
          executed_at: ~U[2025-03-01 10:00:00Z]
        )
      ])

    %{depot: depot}
  end

  test "shows the year with carried-forward losses and the tax", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

    # 2,500 gain − 500 loss carried in from 2024 = 2,000; − 1,000 allowance = 1,000 taxable.
    assert text(view, "#tax-income") =~ "2.000,00"
    assert text(view, "#tax-allowance") =~ "1.000,00"
    # 25 % of 1,000 + 5.5 % Soli
    assert text(view, "#tax-total") =~ "263,75"
    assert has_element?(view, "#tax-sales tr", "SAP SE")
    refute has_element?(view, "#tax-sales-empty")
  end

  test "a loss year shows the carry-forward and no tax", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2024")

    assert text(view, "#tax-carry-forward") =~ "500,00"
    assert text(view, "#tax-total") =~ "0,00"
  end

  test "switches years with the year tabs and shows an empty year", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

    view |> element("#tax-year-2024") |> render_click()
    assert_patch(view, ~p"/depots/steuern?jahr=2024")

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=#{Date.utc_today().year}")
    assert has_element?(view, "#tax-sales-empty")
  end

  test "lists the year's interest and counts it in the estimate", %{
    conn: conn,
    depot: depot
  } do
    {:ok, 1} =
      Finance.CapitalIncomes.upsert_incomes(depot, [
        %{
          kind: "interest",
          name: "Zinsen",
          received_on: ~D[2025-12-01],
          gross_eur: "100",
          tax_withheld_eur: "26.38",
          source: "trade_republic",
          external_id: "i1"
        }
      ])

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

    assert has_element?(view, "#tax-incomes tr", "Zinsen")
    refute has_element?(view, "#tax-incomes-empty")
    # 2,000 from the sales plus 100 interest.
    assert text(view, "#tax-income") =~ "2.100,00"
    assert text(view, "#tax-breakdown") =~ "26,38"

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2024")
    assert has_element?(view, "#tax-incomes-empty")
  end

  test "lists the Vorabpauschale in the year it is received", %{
    conn: conn,
    depot: depot,
    scope: scope
  } do
    isin = "IE00B4L5Y983"

    DepotsFixtures.holding_fixture(depot, %{
      name: "World ETF",
      type: "ETF",
      isin: isin,
      symbol: nil,
      purchase_date: ~D[2025-01-15]
    })

    {:ok, _} = Finance.Tax.put_fund_price(scope, isin, 2026, "110")

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2027")
    assert has_element?(view, "#tax-vp-missing-warning", "Vorabpauschale für 2026")

    {:ok, _} = Finance.Tax.put_fund_price(scope, isin, 2025, "100")

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2027")
    refute has_element?(view, "#tax-vp-missing-warning")
    assert has_element?(view, "#income-vp-#{depot.id}-#{isin}-2026", "Vorabpauschale")
    assert text(view, "#income-vp-#{depot.id}-#{isin}-2026") =~ "22,40"
  end

  test "lists account incomes with the account name and counts them", %{
    conn: conn,
    scope: scope
  } do
    {:ok, account} =
      Finance.Accounts.create_account(scope, %{
        "name" => "comdirect Giro",
        "bank" => "comdirect"
      })

    {:ok, 1} =
      Finance.CapitalIncomes.upsert_incomes(account, [
        %{
          kind: "dividend",
          name: "SAP SE",
          isin: "DE0007164600",
          received_on: ~D[2025-05-01],
          gross_eur: "100",
          tax_withheld_eur: "26.38",
          source: "account",
          external_id: "a1"
        }
      ])

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

    assert has_element?(view, "#tax-incomes tr", "comdirect Giro")
    assert has_element?(view, "#tax-incomes tr", "Dividende")
    # 2,000 from the sales plus 100 dividend.
    assert text(view, "#tax-income") =~ "2.100,00"
  end

  test "the depot page links to the tax overview", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")

    assert {:error, {:live_redirect, %{to: "/depots/steuern"}}} =
             view |> element("#depot-tax-link") |> render_click()
  end

  test "shows each depot against its Freistellungsauftrag", %{
    conn: conn,
    scope: scope,
    depot: depot
  } do
    {:ok, _} = Finance.Tax.update_exemption_orders(scope, %{depot.id => "1000"})

    {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

    # The depot's own 2025 result is 2,500 (the carry-in is not the bank's).
    assert text(view, "#tax-depot-#{depot.id}") =~ "2.500,00"
    assert text(view, "#tax-depot-#{depot.id}") =~ "Über dem Freistellungsauftrag"
  end

  describe "sale simulation" do
    setup %{depot: depot} do
      # The trades of the outer setup net to 0; a later buy of 5 is the position.
      {:ok, 1} =
        Trades.upsert_trades(depot, [
          trade(external_id: "b3", quantity: "5", executed_at: ~U[2026-01-05 10:00:00Z])
        ])

      holding =
        DepotsFixtures.holding_fixture(depot, %{
          isin: "DE0007164600",
          quantity: "5",
          current_price: "300"
        })

      %{holding: holding}
    end

    test "shows the lots, the gain and the extra tax", %{conn: conn, holding: holding} do
      {:ok, view, _html} = live(conn, ~p"/depots/steuern")

      view
      |> form("#sale-sim-form", %{"sim" => %{"holding_id" => holding.id, "quantity" => "5"}})
      |> render_submit()

      assert has_element?(view, "#sale-sim-result")
      # The 5 units come from the 2026 buy at 100: gain 5 × (300 − 100).
      assert view |> element("#sale-sim-gain") |> render() =~ "1.000,00"
      assert has_element?(view, "#sale-sim-lots tr")
    end

    test "entered fees reduce the gain", %{conn: conn, holding: holding} do
      {:ok, view, _html} = live(conn, ~p"/depots/steuern")

      view
      |> form("#sale-sim-form", %{
        "sim" => %{"holding_id" => holding.id, "quantity" => "5", "fees" => "10"}
      })
      |> render_submit()

      assert view |> element("#sale-sim-gain") |> render() =~ "990,00"
      assert has_element?(view, "#sale-sim-fees", "(eingegeben)")
    end

    test "rejects negative fees", %{conn: conn, holding: holding} do
      {:ok, view, _html} = live(conn, ~p"/depots/steuern")

      view
      |> form("#sale-sim-form", %{
        "sim" => %{"holding_id" => holding.id, "quantity" => "5", "fees" => "-1"}
      })
      |> render_submit()

      assert has_element?(view, "#sale-sim-error", "Gebühren können nicht negativ sein")
    end

    test "rejects more units than held", %{conn: conn, holding: holding} do
      {:ok, view, _html} = live(conn, ~p"/depots/steuern")

      view
      |> form("#sale-sim-form", %{"sim" => %{"holding_id" => holding.id, "quantity" => "6"}})
      |> render_submit()

      assert has_element?(view, "#sale-sim-error")
      refute has_element?(view, "#sale-sim-result")
    end
  end

  describe "deductible expenses" do
    test "lists the items of the year with their bookings and export links", %{
      conn: conn,
      scope: scope
    } do
      {:ok, group} = Finance.Transactions.find_or_create_group(scope.user.id, "Spenden")
      :ok = Deductions.put_items(scope, %{group.id => "donations"})

      tx =
        TransactionsFixtures.transaction_fixture(scope, %{
          group_id: group.id,
          booking_date: ~D[2025-03-01],
          value_date: ~D[2025-03-01],
          amount: "-25.00",
          payee: "Tierheim e.V."
        })

      {:ok, view, _html} = live(conn, ~p"/depots/steuern?jahr=2025")

      assert has_element?(view, "#tax-item-donations", "Spenden und Mitgliedsbeiträge")
      assert has_element?(view, "#tax-item-donations", "25,00")
      assert has_element?(view, "#tax-booking-#{tx.id}", "Tierheim e.V.")
      assert has_element?(view, "#tax-export-xlsx[href='/depots/steuern/export/xlsx?jahr=2025']")
      assert has_element?(view, "#tax-export-csv[href='/depots/steuern/export/csv?jahr=2025']")
    end

    test "points to the settings while nothing is mapped", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/depots/steuern")
      assert has_element?(view, "#tax-deductions-empty")
    end
  end
end
