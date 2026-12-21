defmodule FinanceWeb.PrintButtonTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  # Every printable list and report offers the browser print dialog.
  for path <- ~w(/transactions /payments /statements /depots /reports /reports/accounts) do
    test "#{path} has a print button", %{conn: conn} do
      {:ok, view, _html} = live(conn, unquote(path))
      assert has_element?(view, "#print-button[phx-click*='finance:print']")
    end
  end

  # iOS home-screen apps cannot print; the hint dialog offers Safari instead.
  test "the print button comes with the Safari hint dialog", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    assert has_element?(view, "dialog#print-button-hint")
    assert has_element?(view, "#print-button-safari[target='_blank']")
  end

  test "the category report has a print button", %{conn: conn, scope: scope} do
    {:ok, group} = Finance.Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
    {:ok, view, _html} = live(conn, ~p"/reports/categories/#{group.id}")
    assert has_element?(view, "#print-button")
  end
end
