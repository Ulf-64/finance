defmodule Finance.Merchants.Catalog do
  @moduledoc """
  Hand-verified logo URLs for merchants that recur often enough to be worth it.

  Curated rather than discovered. Automatic discovery was tried and rejected:
  most large German retail sites are bot-protected or render via JavaScript, so
  a crawler either finds nothing or — Rossmann's case — gets HTTP 200 with an
  HTML page that would be stored as an "icon". Every URL below was fetched and
  its content inspected by hand.

  Sizes noted because the tile renders at 36px: a 180×180 PNG downscales
  cleanly, a 32×32 `.ico` is merely acceptable.

  Deliberately absent, all three verified as unavailable:

    * `ROSSMANN` — answers 200 with HTML at both well-known paths
    * `KAUFLAND` — nothing at either well-known path
    * `ALDI` — its WAF answers 403 to every user agent except one starting with
      `curl/`. Impersonating curl to get around a deliberate block would be
      dishonest and would break at the next WAF change, so Aldi goes the upload
      route like the local merchants.

  Those, and every local merchant, are covered by upload instead. Entries here
  only prefill; an uploaded icon always wins.
  """

  @urls %{
    # 180×180 PNG
    "LIDL" => "https://lidl.de/apple-touch-icon.png",
    "DM" => "https://dm.de/apple-touch-icon.png",
    "SHELL" =>
      "https://shell.de/etc.clientlibs/amidala/clientlibs/theme-base/resources/favicon/apple-touch-icon.png",
    # 48×48 ICO
    "EDEKA" => "https://edeka.de/favicon.ico",
    "AMAZON" => "https://amazon.de/favicon.ico",
    # 32×32 ICO
    "TELEKOM" => "https://telekom.de/favicon.ico",
    "REWE" => "https://rewe.de/favicon.ico",

    # Banks, keyed by `FinanceWeb.MerchantIcon.bank_key/1` of the account's
    # bank name; shown on account and depot tiles, not on bookings.
    # 180×180 PNG, served without content-type (see HttpIconSource)
    "bank:comdirect" => "https://www.comdirect.de/apple-touch-icon.png",
    # 192×192 PNG
    "bank:deutsche kreditbank (dkb)" => "https://www.dkb.de/apple-touch-icon.png",
    # 180×180 PNG
    "bank:hanseatic bank" =>
      "https://www.hanseaticbank.de/assets/hbcw/build/image/favicon_180x180.png",
    # ICO up to 256×256; the site has no apple-touch icon
    "bank:trade republic" => "https://traderepublic.com/favicon.ico",
    # ICO with six sizes up to 256×256; no apple-touch icon (404 page)
    "bank:crypto.com" => "https://crypto.com/favicon.ico",
    # 180×180 PNG; the well-known paths answer 404, this is the declared one
    "bank:wise" =>
      "https://wise.com/public-resources/assets/icons/wise-personal/apple_touch_icon.png",
    # 180×180 PNG, keyed by the account name: the bank field holds the issuer
    "bank:strike.me" => "https://strike.me/apple-touch-icon.png",
    # 259×259 PNG from PayPal's own CDN; paypal.com has no apple-touch icon
    "bank:paypal" => "https://www.paypalobjects.com/webstatic/icon/pp258.png"
  }

  @doc "Merchant key → verified logo URL."
  @spec urls() :: %{String.t() => String.t()}
  def urls, do: @urls

  @doc "The URL for `merchant_key`, or `nil` when it isn't curated."
  @spec url(String.t()) :: String.t() | nil
  def url(merchant_key), do: Map.get(@urls, merchant_key)

  @doc "Merchant keys this catalogue can prefill."
  @spec keys() :: [String.t()]
  def keys, do: @urls |> Map.keys() |> Enum.sort()
end
