defmodule FinanceWeb.LiquidityLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Notifications

  setup :register_and_log_in_user

  defp account_fixture(scope, attrs) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{"name" => "Giro", "iban" => "DE02120300000000202051"})
      )

    account
  end

  # Three monthly bookings — the minimum the detector needs to call something
  # a monthly series. Dated relative to today so the projection stays live.
  defp monthly_series(scope, payee, amount) do
    today = Date.utc_today()

    for months_back <- 3..1//-1 do
      transaction_fixture(scope, %{
        booking_date: Date.shift(today, month: -months_back),
        payee: payee,
        amount: amount,
        purpose: "#{payee} #{months_back}"
      })
    end
  end

  describe "empty state" do
    test "renders the page and explains where the data comes from", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/liquiditaet")

      assert html =~ "Liquidität"
      assert has_element?(view, "#liquidity-summary")
      assert has_element?(view, "#liquidity-chart")
      assert has_element?(view, "#liquidity-events")
      assert render(view) =~ "Keine erwarteten Buchungen"
    end

    test "does not warn when there is simply no data", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      refute has_element?(view, "#liquidity-warning")
    end
  end

  describe "chart" do
    test "draws the forecast and the reserve line", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#liquidity-chart path[stroke='var(--accent)']")
      assert has_element?(view, "#liquidity-chart #liquidity-reserve")
      refute has_element?(view, "#liquidity-scenario")
    end

    test "adds the what-if run as a second line", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      view
      |> form("#scenario-form", %{
        "scenario" => %{
          "one_off_amount" => "-500",
          "one_off_date" => Date.to_iso8601(Date.add(Date.utc_today(), 5)),
          "monthly_amount" => ""
        }
      })
      |> render_submit()

      assert has_element?(view, "#liquidity-chart #liquidity-scenario")
    end
  end

  describe "with recurring data" do
    setup %{scope: scope} do
      account_fixture(scope, %{
        "balance" => "2000",
        "balance_date" => Date.to_iso8601(Date.utc_today())
      })

      monthly_series(scope, "Vermieter", "-900.00")
      :ok
    end

    test "lists the expected bookings with a running balance", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#liquidity-events table")
      html = render(view)
      assert html =~ "Vermieter"
      assert html =~ "monatlich"
      assert html =~ "-900,00 €"
    end

    test "shows the opening balance", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert render(view) =~ "2.000,00 €"
    end

    test "warns when the projected low point falls below the reserve", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      # 2.000 € against three monthly rents of 900 € goes negative inside 90 days.
      assert has_element?(view, "#liquidity-warning")
    end

    test "the reserve from the notification settings drives the warning",
         %{conn: conn, scope: scope} do
      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"liquidity_threshold" => "50000"})

      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#liquidity-warning")
      assert render(view) =~ "50.000,00 €"
    end

    test "switching the horizon reloads the projection", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      long = render(view)

      short =
        view
        |> element("#horizon-filter")
        |> render_change(%{"horizon" => "30"})

      assert short =~ "In 30 Tagen"
      refute short == long
    end

    test "ignores an out-of-range horizon instead of crashing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      html =
        view
        |> element("#horizon-filter")
        |> render_change(%{"horizon" => "9999"})

      assert html =~ "In 90 Tagen"
    end

    test "offers a 365-day horizon", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#horizon-select option[value='365']")

      html =
        view
        |> element("#horizon-filter")
        |> render_change(%{"horizon" => "365"})

      assert html =~ "In 365 Tagen"
    end

    test "simulates a one-off payment", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      refute has_element?(view, "#scenario-result")

      html =
        view
        |> form("#scenario-form", %{
          "scenario" => %{
            "one_off_amount" => "-500",
            "one_off_date" => Date.to_iso8601(Date.add(Date.utc_today(), 5)),
            "monthly_amount" => ""
          }
        })
        |> render_submit()

      assert has_element?(view, "#scenario-result")
      assert html =~ "Vermögensaufbau"
      assert html =~ "-500,00 €"
    end

    test "amount placeholders show no leading plus sign", %{conn: conn} do
      # A number input sanitises "+200" to an empty value, so a placeholder
      # suggesting that spelling leads to a silently ignored simulation.
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      refute has_element?(view, "#scenario-form input[type=number][placeholder*='+']")
    end

    test "builds the scenario form from form inputs with stable IDs", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#scenario_one_off_amount[name='scenario[one_off_amount]']")
      assert has_element?(view, "#scenario_one_off_date[type=date]")
      assert has_element?(view, "#scenario_monthly_amount[name='scenario[monthly_amount]']")
      assert has_element?(view, "#scenario-submit[type=submit]")
      assert has_element?(view, "#scenario-reset")
    end

    test "says so when the one-off date lies outside the horizon", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      view
      |> form("#scenario-form", %{
        "scenario" => %{
          "one_off_amount" => "-500",
          "one_off_date" => Date.to_iso8601(Date.add(Date.utc_today(), -3)),
          "monthly_amount" => ""
        }
      })
      |> render_submit()

      assert has_element?(view, "#scenario-one-off-ignored")
    end

    test "a one-off inside the horizon shows no such hint", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      view
      |> form("#scenario-form", %{
        "scenario" => %{
          "one_off_amount" => "-500",
          "one_off_date" => Date.to_iso8601(Date.add(Date.utc_today(), 5)),
          "monthly_amount" => ""
        }
      })
      |> render_submit()

      assert has_element?(view, "#scenario-result")
      refute has_element?(view, "#scenario-one-off-ignored")
    end

    test "resetting clears the scenario", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      view
      |> form("#scenario-form", %{
        "scenario" => %{
          "one_off_amount" => "-100",
          "one_off_date" => Date.to_iso8601(Date.utc_today()),
          "monthly_amount" => ""
        }
      })
      |> render_submit()

      assert has_element?(view, "#scenario-result")

      view
      |> element("#scenario-reset")
      |> render_click()

      refute has_element?(view, "#scenario-result")
    end
  end

  describe "variable spending" do
    test "shows the estimated monthly amount", %{conn: conn, scope: scope} do
      today = Date.utc_today()

      for {months_back, payee, amount} <- [
            {3, "Supermarkt A", "-300.00"},
            {2, "Supermarkt B", "-400.00"},
            {1, "Supermarkt C", "-500.00"}
          ] do
        date =
          today
          |> Date.beginning_of_month()
          |> Date.shift(month: -months_back)
          |> Date.add(9)

        transaction_fixture(scope, %{
          booking_date: date,
          payee: payee,
          amount: amount,
          purpose: "Einkauf #{payee}"
        })
      end

      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "#variable-spend")
      assert view |> element("#variable-spend") |> render() =~ "400,00 €"
      assert view |> element("#variable-spend") |> render() =~ "±25 %"
      assert has_element?(view, "#variable-spend-hint")
    end

    test "lists the categories behind the weekly rate", %{conn: conn, scope: scope} do
      today = Date.utc_today()
      groceries = group_fixture(scope, "Lebensmittel")

      for {months_back, amount} <- [{3, "-300.00"}, {2, "-400.00"}, {1, "-500.00"}] do
        date =
          today
          |> Date.beginning_of_month()
          |> Date.shift(month: -months_back)
          |> Date.add(9)

        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Supermarkt #{months_back}",
          amount: amount,
          group_id: groceries.id
        })
      end

      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      assert has_element?(view, "details[id^='variable-categories-']", "Lebensmittel")
      assert has_element?(view, "details[id^='variable-categories-']", "92,31 €")
    end
  end

  describe "scoping" do
    test "another user's recurring data does not show up", %{conn: conn} do
      other = Finance.AccountsFixtures.user_scope_fixture()
      monthly_series(other, "Fremdmiete", "-900.00")

      {:ok, view, _html} = live(conn, ~p"/liquiditaet")

      refute render(view) =~ "Fremdmiete"
    end
  end
end
