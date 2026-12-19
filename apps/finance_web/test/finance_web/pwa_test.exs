defmodule FinanceWeb.PwaTest do
  use FinanceWeb.ConnCase

  test "serves the web app manifest", %{conn: conn} do
    conn = get(conn, "/manifest.webmanifest")
    assert response(conn, 200)
    assert response_content_type(conn, :json) =~ "application/manifest+json"
    assert %{"display" => "standalone", "start_url" => "/"} = Jason.decode!(conn.resp_body)
  end

  test "serves the service worker and offline page", %{conn: conn} do
    assert get(conn, "/sw.js") |> response(200)
    assert get(conn, "/offline.html") |> response(200)
  end

  test "root layout links manifest, favicon and apple touch icon", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(rel="manifest")
    assert html =~ "/images/favicon.svg"
    assert html =~ "/favicon.ico"
    assert html =~ ~s(rel="apple-touch-icon")
  end
end
