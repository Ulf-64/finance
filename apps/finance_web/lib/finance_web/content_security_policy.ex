defmodule FinanceWeb.ContentSecurityPolicy do
  @moduledoc """
  Sets a Content-Security-Policy on every browser response.

  Scripts must come from the app itself or carry the per-request nonce that
  this plug assigns as `:csp_nonce`; the root layout and the ErrorTracker and
  LiveDashboard pages put it on their inline scripts. Inline styles stay
  allowed because templates and LiveView use `style` attributes. Images allow
  `data:` URIs, which daisyUI uses in its CSS.
  """

  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    nonce = 18 |> :crypto.strong_rand_bytes() |> Base.encode64()

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("content-security-policy", policy(nonce))
  end

  defp policy(nonce) do
    Enum.join(
      [
        "default-src 'self'",
        "script-src 'self' 'nonce-#{nonce}'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data:",
        "font-src 'self' data:",
        "connect-src 'self'",
        "frame-src 'self'",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'self'"
      ],
      "; "
    )
  end
end
