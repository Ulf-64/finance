defmodule Finance.Merchants.HttpIconSource do
  @moduledoc """
  Downloads a logo over HTTP.

  Only ever called with URLs from `Finance.Merchants.Catalog` — never with a URL
  derived from booking text. That matters: `payee` comes out of a downloaded CSV
  and is untrusted input, so turning it into an outbound request would make this
  an SSRF tool. The catalogue is the allowlist.

  Content validation happens in `Finance.Merchants`, not here: this module's job
  is transport, and the caller has to reject an HTML page whatever its source.
  """

  @behaviour Finance.Merchants.IconSource

  # Honest, not browser-impersonating. Measured: every catalogue host serves the
  # asset for this UA. Claiming to be a browser without any of a browser's other
  # signals is what WAFs flag, so the truthful string also works better.
  @user_agent "finance_umbrella/1.0 (personal finance app)"

  @impl true
  def fetch(url) when is_binary(url) do
    case Req.get(url,
           headers: [{"user-agent", @user_agent}],
           receive_timeout: 10_000,
           max_redirects: 3,
           # Bytes, not a decoded body — Req would otherwise try to parse.
           decode_body: false
         ) do
      {:ok, %Req.Response{status: 200, body: body} = resp} when is_binary(body) ->
        {:ok, %{body: body, content_type: content_type(resp, url)}}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def fetch(_), do: {:error, :invalid_url}

  # Strip any `; charset=…` so the value can be matched against a plain list.
  defp content_type(resp, url) do
    case Req.Response.get_header(resp, "content-type") do
      [value | _] -> value |> String.split(";") |> hd() |> String.trim() |> String.downcase()
      [] -> content_type_from_extension(url)
    end
  end

  # Some servers (comdirect) send no content-type at all. The extension of the
  # curated URL is only a hint: the caller still checks the leading bytes.
  defp content_type_from_extension(url) do
    case url |> URI.parse() |> Map.get(:path, "") |> to_string() |> Path.extname() do
      ".png" -> "image/png"
      ".ico" -> "image/x-icon"
      ".svg" -> "image/svg+xml"
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      ".webp" -> "image/webp"
      _other -> ""
    end
  end
end
