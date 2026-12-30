defmodule FinanceWeb.MerchantIconControllerTest do
  use FinanceWeb.ConnCase, async: false

  setup :register_and_log_in_user

  alias Finance.Merchants
  alias Finance.Merchants.IconSourceStub

  @png IconSourceStub.png()

  test "serves the stored bytes with the stored content type", %{conn: conn, scope: scope} do
    {:ok, _} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")

    conn = get(conn, ~p"/merchants/EDEKA/icon")

    assert conn.status == 200
    assert conn.resp_body == @png
    assert ["image/png" <> _] = get_resp_header(conn, "content-type")
    # The URL is versioned by the icon's timestamp, so it can be cached hard.
    assert ["private, max-age=31536000, immutable"] = get_resp_header(conn, "cache-control")
  end

  test "an SVG opened directly cannot run scripts on the app origin", %{
    conn: conn,
    scope: scope
  } do
    svg = ~s|<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"><rect/></svg>|
    {:ok, _} = Merchants.store_upload(scope, "AMAZON", svg, "image/svg+xml")

    conn = get(conn, ~p"/merchants/AMAZON/icon")

    assert conn.status == 200
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "sandbox"
    assert csp =~ "default-src 'none'"
    assert ["nosniff"] = get_resp_header(conn, "x-content-type-options")
  end

  test "serves logos whose key contains spaces and parentheses", %{conn: conn, scope: scope} do
    # Bank logos are keyed by the bank name, e.g. "bank:deutsche kreditbank (dkb)".
    key = "bank:deutsche kreditbank (dkb)"
    {:ok, _} = Merchants.store_upload(scope, key, @png, "image/png")
    icon = Map.fetch!(Merchants.list(scope), key)

    conn = get(conn, FinanceWeb.MerchantIcon.icon_path(key, icon))

    assert conn.status == 200
    assert conn.resp_body == @png
  end

  test "404 for a merchant without a logo", %{conn: conn} do
    assert get(conn, ~p"/merchants/GIBTESNICHT/icon").status == 404
  end

  test "does not serve another user's logo", %{conn: conn} do
    other = Finance.AccountsFixtures.user_scope_fixture()
    {:ok, _} = Merchants.store_upload(other, "EDEKA", @png, "image/png")

    # Merchant keys are guessable, so scoping is what keeps uploads private.
    assert get(conn, ~p"/merchants/EDEKA/icon").status == 404
  end

  test "requires a logged-in user", %{conn: conn} do
    conn =
      conn
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.delete_session(:user_token)
      |> get(~p"/merchants/EDEKA/icon")

    assert redirected_to(conn) == ~p"/users/log-in"
  end
end
