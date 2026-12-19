defmodule FinanceWeb.SavedFilterLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.SavedFilters

  test "saves the current filter and shows it as a chip", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

    view |> element("#open-save-filter") |> render_click()
    assert has_element?(view, "#saved-filter-form")

    view
    |> form("#saved-filter-form", %{"saved_filter" => %{"name" => "Alle Zeiträume"}})
    |> render_submit()

    assert [filter] = SavedFilters.list(scope)
    assert filter.params == %{"all" => "1"}
    assert has_element?(view, "#saved-filter-#{filter.id}")
    assert render(view) =~ "Alle Zeiträume"
  end

  test "applies a saved filter", %{conn: conn, scope: scope} do
    {:ok, filter} = SavedFilters.create(scope, "Alle", %{"all" => "1"})

    {:ok, view, _html} = live(conn, ~p"/transactions")

    view |> element("#saved-filter-#{filter.id}") |> render_click()
    assert_patch(view, ~p"/transactions?all=1")
  end

  test "deletes a saved filter", %{conn: conn, scope: scope} do
    {:ok, filter} = SavedFilters.create(scope, "Alle", %{"all" => "1"})

    {:ok, view, _html} = live(conn, ~p"/transactions?all=1")

    view |> element("#delete-saved-filter-#{filter.id}") |> render_click()

    assert SavedFilters.list(scope) == []
    refute has_element?(view, "#saved-filter-#{filter.id}")
  end

  test "shows a duplicate-name error", %{conn: conn, scope: scope} do
    {:ok, _} = SavedFilters.create(scope, "Alle", %{"all" => "1"})

    {:ok, view, _html} = live(conn, ~p"/transactions?all=1")
    view |> element("#open-save-filter") |> render_click()

    view
    |> form("#saved-filter-form", %{"saved_filter" => %{"name" => "Alle"}})
    |> render_submit()

    assert render(view) =~ "existiert bereits"
    assert length(SavedFilters.list(scope)) == 1
  end

  test "does not pin the implicit month or search scope", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/transactions")

    view |> element("#open-save-filter") |> render_click()

    view
    |> form("#saved-filter-form", %{"saved_filter" => %{"name" => "Aktueller Monat"}})
    |> render_submit()

    assert [filter] = SavedFilters.list(scope)
    assert filter.params == %{}
  end
end
