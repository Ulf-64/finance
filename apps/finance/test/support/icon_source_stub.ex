defmodule Finance.Merchants.IconSourceStub do
  @moduledoc """
  Deterministic icon source for tests — no network.

  Keyed on the URL so a test can exercise each outcome:

    * a URL containing `"html"` → HTTP 200 with an HTML body and
      `content-type: text/html`, i.e. the bot-protection case that must not be
      stored (Rossmann behaves exactly like this)
    * a URL containing `"lying"` → 200, `content-type: image/png`, HTML body:
      a server that misreports, which only a byte check catches
    * a URL containing `"missing"` → 404
    * a URL containing `"boom"` → transport error
    * a URL ending in `"/linked"` → an HTML page whose `<link>` tags point at
      a small icon that 404s (`/missing-16.png`), a 32px icon and an
      apple-touch icon, for `Finance.Merchants.fetch_from_url/3`
    * anything else → a real 1×1 PNG

  One real catalogue host is wired to the blocked case: `rewe` behaves like a
  bot-protected site, so `Finance.Merchants.fetch_catalog/1`'s error path is
  exercised against the actual catalogue instead of a synthetic one.
  """

  @behaviour Finance.Merchants.IconSource

  # Smallest valid PNG: 1×1, transparent.
  @png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44,
         0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F,
         0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00,
         0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
         0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82>>

  @html "<!DOCTYPE html><html><body>Access denied</body></html>"

  @linked_page """
  <html><head>
    <link rel="icon" sizes="16x16" href="/missing-16.png">
    <LINK REL="shortcut icon" href='/icon-32.png?v=1&amp;x=2' sizes="32x32">
    <link rel="apple-touch-icon" href="https://cdn.example.test/touch.png">
    <link rel="stylesheet" href="/app.css">
  </head></html>
  """

  def png, do: @png

  @impl true
  def fetch(url) when is_binary(url) do
    cond do
      String.ends_with?(url, "/linked") -> {:ok, %{body: @linked_page, content_type: "text/html"}}
      String.contains?(url, "boom") -> {:error, :econnrefused}
      String.contains?(url, "missing") -> {:error, {:http_status, 404}}
      String.contains?(url, "lying") -> {:ok, %{body: @html, content_type: "image/png"}}
      String.contains?(url, "html") -> {:ok, %{body: @html, content_type: "text/html"}}
      String.contains?(url, "rewe") -> {:ok, %{body: @html, content_type: "text/html"}}
      true -> {:ok, %{body: @png, content_type: "image/png"}}
    end
  end

  def fetch(_), do: {:error, :invalid_url}
end
