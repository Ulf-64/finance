defmodule FinanceWeb.MatchLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.TransactionsFixtures
  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  defp duplicate_pair(scope) do
    first =
      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-01],
        amount: "-50.00",
        payee: "Amazon",
        payer: "Amazon"
      })

    second =
      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-03],
        amount: "-50.00",
        payee: "Amazon",
        payer: "Amazon"
      })

    {first, second}
  end

  describe "Abgleich" do
    test "renders an empty state without candidates", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/abgleich")

      assert has_element?(view, "#match-empty")
      refute has_element?(view, "#duplicates")
      refute has_element?(view, "#refunds")
    end

    test "lists a duplicate pair", %{conn: conn, scope: scope} do
      {first, second} = duplicate_pair(scope)

      {:ok, view, html} = live(conn, ~p"/transactions/abgleich")

      assert has_element?(view, "#duplicates")
      assert html =~ "Amazon"
      assert html =~ "2 Tage Abstand"
      assert has_element?(view, "#confirm-duplicate-#{first.id}-#{second.id}")
      assert has_element?(view, "#dismiss-duplicate-#{first.id}-#{second.id}")
    end

    test "lists a refund pair", %{conn: conn, scope: scope} do
      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-01],
        amount: "-100.00",
        payee: "Amazon",
        payer: "Amazon"
      })

      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-10],
        amount: "100.00",
        payee: "Amazon",
        payer: "Amazon"
      })

      {:ok, view, html} = live(conn, ~p"/transactions/abgleich")

      assert has_element?(view, "#refunds")
      assert html =~ "9 Tage später"
      assert has_element?(view, "#refunds button[phx-click='confirm']")
    end

    test "confirming a duplicate moves it to the confirmed section", %{
      conn: conn,
      scope: scope
    } do
      duplicate_pair(scope)

      {:ok, view, _html} = live(conn, ~p"/transactions/abgleich")

      view
      |> element("#duplicates button[phx-click='confirm']")
      |> render_click()

      assert render(view) =~ "Zuordnung gespeichert."
      refute has_element?(view, "#duplicates")
      assert has_element?(view, "#confirmed-matches")
      assert render(view) =~ "Dublette"
    end

    test "dismissing a pair removes it without confirming", %{conn: conn, scope: scope} do
      duplicate_pair(scope)

      {:ok, view, _html} = live(conn, ~p"/transactions/abgleich")

      view
      |> element("#duplicates button[phx-click='dismiss']")
      |> render_click()

      assert render(view) =~ "Vorschlag ignoriert."
      refute has_element?(view, "#duplicates")
      refute has_element?(view, "#confirmed-matches")
    end

    test "undoing a confirmed match proposes the pair again", %{conn: conn, scope: scope} do
      duplicate_pair(scope)

      {:ok, view, _html} = live(conn, ~p"/transactions/abgleich")

      view |> element("#duplicates button[phx-click='confirm']") |> render_click()
      view |> element("#confirmed-matches button[phx-click='undo']") |> render_click()

      assert render(view) =~ "Zuordnung aufgehoben."
      assert has_element?(view, "#duplicates")
      refute has_element?(view, "#confirmed-matches")
    end
  end
end
