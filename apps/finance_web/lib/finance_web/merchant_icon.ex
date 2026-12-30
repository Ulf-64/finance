defmodule FinanceWeb.MerchantIcon do
  @moduledoc """
  Derives a stable visual identity for the counterparty of a booking:
  initials plus a colour, both computed from the merchant's name.

  The point is recognition while scanning the list, which only works if the
  *same* merchant always looks the same. German bank exports make that the hard
  part — one supermarket arrives as `EDEKA.KELS.0432/MUELHEIM`, as
  `EDK.LMM.PASCHMANN/MUELHEIM.RUHR` and as `EDEKA.WIESCHER.WEG/MUELHEIM`. So
  the work here is `key/1`, which boils those down to one token; initials and
  colour are trivial functions of it.

  No logos: they'd mean either shipping other people's trademarks or asking a
  third party what you buy, and this is a finance app.
  """

  use Phoenix.Component

  import FinanceWeb.CoreComponents, only: [icon: 1]

  @doc """
  Tile for a booking's counterparty, in order of preference: the stored logo, a
  monogram on a merchant-specific colour, or a category symbol when the
  counterparty has no usable name.

  `icons` is the map from `Finance.Merchants.list/1`, passed in once per render
  so a list of 50 rows doesn't run 50 queries.

  Decorative — the merchant is already written next to it in text, so this is
  `aria-hidden` and adds nothing for a screen reader.
  """
  attr :transaction, :map, required: true
  attr :icons, :map, default: %{}

  def avatar(assigns) do
    merchant = key(assigns.transaction)

    assigns =
      assigns
      |> assign(:merchant, merchant)
      |> assign(:icon, merchant && Map.get(assigns.icons, merchant))

    ~H"""
    <img
      :if={@icon}
      src={icon_path(@merchant, @icon)}
      alt=""
      class="mt-0.5 size-9 shrink-0 rounded-lg bg-white object-contain p-0.5 ring-1 ring-inset ring-base-300"
      aria-hidden="true"
    />
    <div
      :if={is_nil(@icon) and @merchant}
      class="merchant-avatar mt-0.5 grid size-9 shrink-0 place-items-center rounded-lg text-xs font-semibold tracking-tight"
      style={"--merchant-hue: #{hue(@merchant)}"}
      title={@merchant}
      aria-hidden="true"
    >
      {initials(@merchant)}
    </div>
    <div
      :if={is_nil(@merchant)}
      class="mt-0.5 grid size-9 shrink-0 place-items-center rounded-lg bg-base-200 text-base-content/50"
      aria-hidden="true"
    >
      <.icon name={fallback_icon(category_name(@transaction))} class="size-4" />
    </div>
    """
  end

  @doc """
  URL for a stored logo. The icon's timestamp is in the query string so
  replacing a logo busts the cache instead of leaving the old one on screen.
  """
  @spec icon_path(String.t(), map()) :: String.t()
  def icon_path(merchant_key, %{updated_at: updated_at}) do
    # Path segments are decoded without turning "+" into a space, so the key is
    # percent-encoded here instead of form-encoded ("bank:trade republic").
    key = URI.encode(merchant_key, &URI.char_unreserved?/1)
    "/merchants/#{key}/icon?v=#{version(updated_at)}"
  end

  # `timestamps()` stores naive datetimes, so this can't go through DateTime.
  defp version(%NaiveDateTime{} = at), do: NaiveDateTime.diff(at, ~N[1970-01-01 00:00:00])
  defp version(%DateTime{} = at), do: DateTime.to_unix(at)
  defp version(_), do: 0

  defp category_name(%{group: %{name: name}}), do: name
  defp category_name(_), do: nil

  # DKB appends the merchant's address after a slash. Everything past the first
  # one is location, never identity.
  @address_separator "/"

  # Tokens that carry no identity: legal forms, transaction boilerplate, the
  # marketing tail German retailers append, and provider filler.
  #
  # The last line holds the German articles. Without those, "Die
  # Tierarztpraxis", "DIE HAUTAERZTE" and "Die.Schoenmacherei" all collapse to
  # DIE and three unrelated merchants end up sharing one tile.
  @noise ~w(
    GMBH MBH AG KG SE CO OHG EG EK UG SARL INC LTD PLC NV BV
    SAGT DANKE FIL FILIALE GIR ELV ISSUER NOTPROVIDED
    MKTP COM BILL DE EUR
    U UND AN AM IN IM
    DIE DER DAS DEN DEM VOM ZUM ZUR BEI
  )

  # Abbreviations the merchants themselves book under, which no rule can
  # derive: `EDK.LMM.PASCHMANN` and `EDEKA.KELS.0432` are one chain, and
  # `AMZN.Mktp.DE` is Amazon. Without this the same shop gets two tiles.
  # Only entries actually observed in the exports belong here.
  @aliases %{
    "EDK" => "EDEKA",
    "AMZN" => "AMAZON"
  }

  @doc """
  Canonical, comparable name for the booking's counterparty.

  Returns `nil` when nothing identity-bearing is left — the caller then falls
  back to a category symbol rather than inventing initials.
  """
  @spec key(map()) :: String.t() | nil
  def key(transaction) do
    transaction
    |> counterparty_text()
    |> normalize()
    |> unalias()
  end

  @doc """
  The counterparty as the bank wrote it, without the address DKB appends after
  a slash. /merchants offers the most frequent one as the default display name.
  """
  @spec counterparty_name(map()) :: String.t() | nil
  def counterparty_name(transaction) do
    case counterparty_text(transaction) do
      nil ->
        nil

      text ->
        text
        |> String.split(@address_separator, parts: 2)
        |> hd()
        |> String.trim()
        |> case do
          "" -> nil
          name -> name
        end
    end
  end

  defp unalias(nil), do: nil
  defp unalias(token), do: Map.get(@aliases, token, token)

  # A merchant from `Finance.Merchants.Assignments` replaces the counterparty.
  defp counterparty_text(%{merchant: merchant}) when is_binary(merchant) and merchant != "",
    do: merchant

  # Expenses name the payee, income names the payer — mirrors the direction
  # logic in `Finance.Transactions.SubscriptionDetector`.
  defp counterparty_text(%{amount: %Decimal{} = amount, payee: payee, payer: payer}) do
    if Decimal.negative?(amount) do
      first_present(payee, payer)
    else
      first_present(payer, payee)
    end
  end

  defp counterparty_text(%{payee: payee, payer: payer}), do: first_present(payee, payer)

  defp first_present(a, _b) when is_binary(a) and a != "", do: a
  defp first_present(_a, b) when is_binary(b) and b != "", do: b
  defp first_present(_a, _b), do: nil

  defp normalize(nil), do: nil

  defp normalize(text) do
    text
    |> String.split(@address_separator, parts: 2)
    |> hd()
    |> String.replace(~r/[.,\-_&]+/u, " ")
    |> String.split(~r/\s+/u, trim: true)
    |> Enum.map(&String.upcase/1)
    |> Enum.reject(&noise?/1)
    |> List.first()
  end

  # Store numbers (`0432`), card references (`NA7337S24`) and single letters
  # (`H.CZAIKOWSKI` → the `H`) are all non-identifying.
  defp noise?(token) do
    token in @noise or String.length(token) < 2 or String.match?(token, ~r/\d/)
  end

  @doc """
  Logo key for a bank name (`account.bank`, `depot.bank`), e.g.
  `"bank:comdirect"`. The prefix keeps bank logos apart from merchant keys,
  which are upper-case tokens. `Finance.Merchants.Catalog` uses these keys.
  """
  @spec bank_key(String.t()) :: String.t()
  def bank_key(name) when is_binary(name),
    do: "bank:" <> (name |> String.trim() |> String.downcase())

  @doc """
  Tile for an account, depot or bank connection: the stored logo of the bank,
  otherwise its initial on a colour derived from the name.

  `icons` is the map from `Finance.Merchants.list/1`. Decorative, like
  `avatar/1`: the bank is written next to it.

  `fallback` is a second name whose logo is used when `name` has none, e.g. an
  account named after the service ("Strike.me") whose bank field holds the
  IBAN issuer ("Banking Circle").
  """
  attr :name, :string, required: true
  attr :fallback, :string, default: nil
  attr :icons, :map, default: %{}

  def bank_tile(assigns) do
    key = bank_key(assigns.name)

    key =
      if Map.has_key?(assigns.icons, key) or is_nil(assigns.fallback),
        do: key,
        else: bank_key(assigns.fallback)

    assigns = assign(assigns, key: key, icon: Map.get(assigns.icons, key))

    ~H"""
    <img
      :if={@icon}
      src={icon_path(@key, @icon)}
      alt=""
      class="size-9 shrink-0 rounded-lg bg-white object-contain p-0.5 ring-1 ring-inset ring-base-300"
      aria-hidden="true"
    />
    <span
      :if={is_nil(@icon)}
      class="merchant-avatar grid size-9 shrink-0 place-items-center rounded-lg text-xs font-semibold"
      style={"--merchant-hue: #{hue(@name)}"}
      aria-hidden="true"
    >
      {@name |> String.first() |> String.upcase()}
    </span>
    """
  end

  @doc """
  Two-letter monogram for `key/1`'s result. Two letters rather than one: `E`
  alone can't tell Edeka from Esso.
  """
  @spec initials(String.t()) :: String.t()
  def initials(key) when is_binary(key), do: key |> String.slice(0, 2) |> String.upcase()

  @doc """
  Hue (0–359) for the tile, derived from `key`.

  Only the hue is computed here — lightness and chroma live in CSS so each
  theme can pick values that stay readable. `:erlang.phash2/1` is stable across
  releases, so a merchant keeps its colour.
  """
  @spec hue(String.t()) :: non_neg_integer()
  def hue(key) when is_binary(key), do: :erlang.phash2(key, 360)

  @doc """
  Fallback symbol when there's no usable merchant name, keyed on the category.
  Deliberately coarse: it only has to hint at the kind of booking.
  """
  @spec fallback_icon(String.t() | nil) :: String.t()
  def fallback_icon("Lebensmittel"), do: "hero-shopping-cart-mini"
  def fallback_icon("Drogerie"), do: "hero-shopping-cart-mini"
  def fallback_icon("Wohnen und Miete"), do: "hero-home-mini"
  def fallback_icon("Versorger"), do: "hero-bolt-mini"
  def fallback_icon("Versicherung"), do: "hero-shield-check-mini"
  def fallback_icon("Transport"), do: "hero-truck-mini"
  def fallback_icon("Auto"), do: "hero-wrench-screwdriver-mini"
  def fallback_icon("Gesundheit"), do: "hero-heart-mini"
  def fallback_icon("Freizeit"), do: "hero-ticket-mini"
  def fallback_icon("Sport"), do: "hero-trophy-mini"
  def fallback_icon("Shopping"), do: "hero-shopping-bag-mini"
  def fallback_icon("Gastronomie"), do: "hero-cake-mini"
  def fallback_icon("Einkommen"), do: "hero-arrow-trending-up-mini"
  def fallback_icon("Bankgebühren"), do: "hero-building-library-mini"
  def fallback_icon("Bargeld"), do: "hero-banknotes-mini"
  def fallback_icon("Umbuchung"), do: "hero-arrows-right-left-mini"
  def fallback_icon("Sparen"), do: "hero-banknotes-mini"
  def fallback_icon("Körperpflege"), do: "hero-sparkles-mini"
  def fallback_icon("Finanzamt"), do: "hero-document-text-mini"
  def fallback_icon("Urlaub"), do: "hero-sun-mini"
  def fallback_icon(_), do: "hero-question-mark-circle-mini"
end
