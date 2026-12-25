defmodule Finance.Merchants.HttpIconSource do
  @moduledoc """
  Downloads a logo over HTTP.

  Called with URLs from `Finance.Merchants.Catalog` and with URLs the signed-in
  user types on /merchants — never with a URL derived from booking text: `payee`
  comes out of a downloaded CSV and is untrusted input. Because typed URLs are
  not on an allowlist, every request (and every redirect) must point at a
  public address; loopback, private, link-local and CGNAT ranges (the tailnet)
  are refused, so this cannot be used to probe the server's own network.

  Content validation happens in `Finance.Merchants`, not here: this module's job
  is transport, and the caller has to reject an HTML page whatever its source.
  """

  @behaviour Finance.Merchants.IconSource

  # Honest, not browser-impersonating. Measured: every catalogue host serves the
  # asset for this UA. Claiming to be a browser without any of a browser's other
  # signals is what WAFs flag, so the truthful string also works better.
  @user_agent "finance_umbrella/1.0 (personal finance app)"

  @max_redirects 3

  @impl true
  def fetch(url) when is_binary(url), do: fetch(url, @max_redirects)

  def fetch(_), do: {:error, :invalid_url}

  # Redirects are followed by hand so each target passes the address check.
  defp fetch(url, redirects_left) do
    with {:ok, uri} <- public_uri(url) do
      case Req.get(url,
             headers: [{"user-agent", @user_agent}],
             receive_timeout: 10_000,
             redirect: false,
             retry: false,
             # Bytes, not a decoded body — Req would otherwise try to parse.
             decode_body: false
           ) do
        {:ok, %Req.Response{status: 200, body: body} = resp} when is_binary(body) ->
          {:ok, %{body: body, content_type: content_type(resp, url)}}

        {:ok, %Req.Response{status: status} = resp} when status in [301, 302, 303, 307, 308] ->
          case {Req.Response.get_header(resp, "location"), redirects_left} do
            {[location | _], left} when left > 0 ->
              uri |> URI.merge(location) |> URI.to_string() |> fetch(left - 1)

            _ ->
              {:error, {:http_status, status}}
          end

        {:ok, %Req.Response{status: status}} ->
          {:error, {:http_status, status}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Accepts an http(s) URL whose host resolves only to public addresses.
  Returns `{:error, :invalid_url}`, `{:error, :private_address}` or
  `{:error, :nxdomain}` otherwise.
  """
  def public_uri(url) do
    with %URI{scheme: scheme, host: host} = uri when scheme in ["http", "https"] <-
           URI.parse(url),
         true <- (is_binary(host) and host != "") || {:error, :invalid_url},
         {:ok, addresses} <- resolve(host) do
      if Enum.any?(addresses, &private_address?/1),
        do: {:error, :private_address},
        else: {:ok, uri}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_url}
    end
  end

  defp resolve(host) do
    host = String.to_charlist(host)

    addresses =
      Enum.flat_map([:inet, :inet6], fn family ->
        case :inet.getaddrs(host, family) do
          {:ok, list} -> list
          {:error, _} -> []
        end
      end)

    if addresses == [], do: {:error, :nxdomain}, else: {:ok, addresses}
  end

  defp private_address?({a, b, _, _}) do
    a in [0, 10, 127] or (a == 100 and b in 64..127) or (a == 169 and b == 254) or
      (a == 172 and b in 16..31) or (a == 192 and b == 168) or a >= 224
  end

  # IPv4-mapped (::ffff:a.b.c.d) is checked as IPv4.
  defp private_address?({0, 0, 0, 0, 0, 0xFFFF, ab, cd}) do
    private_address?({div(ab, 256), rem(ab, 256), div(cd, 256), rem(cd, 256)})
  end

  defp private_address?({0, 0, 0, 0, 0, 0, 0, n}) when n in [0, 1], do: true
  # fc00::/7 (unique local), fe80::/10 (link-local), ff00::/8 (multicast)
  defp private_address?({first, _, _, _, _, _, _, _}),
    do: first in 0xFC00..0xFDFF or first in 0xFE80..0xFEBF or first >= 0xFF00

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
