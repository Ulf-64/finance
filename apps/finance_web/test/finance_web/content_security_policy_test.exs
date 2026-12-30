defmodule FinanceWeb.ContentSecurityPolicyTest do
  use FinanceWeb.ConnCase, async: false

  test "browser responses carry a policy whose nonce matches the inline scripts", %{conn: conn} do
    conn = get(conn, ~p"/users/log-in")
    html = html_response(conn, 200)

    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "object-src 'none'"
    assert csp =~ "frame-ancestors 'self'"
    [_, nonce] = Regex.run(~r/script-src 'self' 'nonce-([^']+)'/, csp)

    inline_scripts =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("script:not([src])")
      |> Enum.map(&LazyHTML.attribute(&1, "nonce"))

    assert inline_scripts != []
    assert Enum.all?(inline_scripts, &(&1 == [nonce]))
  end

  test "every request gets a fresh nonce", %{conn: conn} do
    [a] = conn |> get(~p"/users/log-in") |> get_resp_header("content-security-policy")
    [b] = build_conn() |> get(~p"/users/log-in") |> get_resp_header("content-security-policy")

    refute a == b
  end
end
