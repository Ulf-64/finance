defmodule FinanceWeb.PageControllerTest do
  use FinanceWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)
    assert html =~ "Verstehe, wohin"
    assert html =~ "Kostenlos starten"
    assert html =~ "Dateiimporte"
    assert html =~ "Banken direkt anbinden"
    assert html =~ "Kontoauszüge archiviert"
    assert html =~ "Alerts per Telegram"
    # Card titles with "&" must not be escaped twice.
    assert html =~ "comdirect &amp; Trade Republic"
    refute html =~ "&amp;amp;"
  end

  test "GET / groups the features into themed sections", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()

    for id <- ~w(features-banks features-organize features-insights features-payments
                 features-wealth) do
      refute Enum.empty?(LazyHTML.query(html, "##{id}")), "missing section ##{id}"
      refute Enum.empty?(LazyHTML.query(html, "#feature-nav a[href='##{id}']"))
    end

    assert LazyHTML.text(LazyHTML.query(html, "#features-payments")) =~
             "Überweisungen mit Bankfreigabe"
  end

  test "redirects authenticated users to the dashboard", %{conn: conn} do
    user = Finance.AccountsFixtures.user_fixture()
    conn = log_in_user(conn, user)

    assert redirected_to(get(conn, ~p"/")) == ~p"/dashboard"
  end
end
