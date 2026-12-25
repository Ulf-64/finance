defmodule Finance.Merchants do
  @moduledoc """
  Stored merchant logos.

  Three ways in, and the order matters: `fetch_catalog/1` prefills the handful
  of chains with verified URLs; `store_upload/4` and `fetch_from_url/3` (a
  website the user names) cover everything else and always win over a
  catalogue icon. Many sites resist automation, so an upload from the browser
  stays the reliable fallback for the long tail.

  `merchant_key` is an opaque string here; `FinanceWeb.MerchantIcon.key/1` owns
  what a merchant is.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.Merchants.Catalog
  alias Finance.Merchants.Icon
  alias Finance.Merchants.IconSource
  alias Finance.Merchants.Name
  alias Finance.Repo

  ## Reads

  @doc """
  Metadata for every stored icon, keyed by merchant key. Excludes the bytes so
  a list view doesn't drag megabytes into memory.
  """
  @spec list(Scope.t()) :: %{String.t() => map()}
  def list(%Scope{} = scope) do
    from(i in Icon,
      where: i.user_id == ^scope.user.id,
      select: %{
        merchant_key: i.merchant_key,
        content_type: i.content_type,
        byte_size: i.byte_size,
        source: i.source,
        updated_at: i.updated_at
      }
    )
    |> Repo.all()
    |> Map.new(&{&1.merchant_key, &1})
  end

  @doc """
  The stored bytes for one merchant, or `nil`. Used by the controller that
  serves the image.
  """
  @spec fetch_data(Scope.t(), String.t()) :: %Icon{} | nil
  def fetch_data(%Scope{} = scope, merchant_key) do
    Repo.get_by(Icon, user_id: scope.user.id, merchant_key: merchant_key)
  end

  @doc "The display names the user set, keyed by merchant key."
  @spec list_names(Scope.t()) :: %{String.t() => String.t()}
  def list_names(%Scope{} = scope) do
    from(n in Name, where: n.user_id == ^scope.user.id, select: {n.merchant_key, n.name})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Saves the display name for `merchant_key`. A blank name removes it, so the
  name derived from the bookings applies again.
  """
  @spec put_name(Scope.t(), String.t(), String.t()) ::
          {:ok, %Name{} | nil} | {:error, Ecto.Changeset.t()}
  def put_name(%Scope{} = scope, merchant_key, name)
      when is_binary(merchant_key) and is_binary(name) do
    existing = Repo.get_by(Name, user_id: scope.user.id, merchant_key: merchant_key)

    if String.trim(name) == "" do
      if existing, do: Repo.delete!(existing)
      {:ok, nil}
    else
      (existing || %Name{user_id: scope.user.id, merchant_key: merchant_key})
      |> Name.changeset(%{name: name})
      |> Repo.insert_or_update()
    end
  end

  ## Writes

  @doc """
  Stores an uploaded file for `merchant_key`, replacing whatever was there.

  Validated exactly like a fetched one — a file picker filters by extension,
  which says nothing about the contents.
  """
  @spec store_upload(Scope.t(), String.t(), binary(), String.t()) ::
          {:ok, %Icon{}} | {:error, term()}
  def store_upload(%Scope{} = scope, merchant_key, data, content_type) do
    with :ok <- validate_image(data, content_type) do
      upsert(scope, merchant_key, %{
        data: data,
        content_type: content_type,
        source: "upload",
        source_url: nil
      })
    end
  end

  @doc "Removes the stored icon, so the generated monogram takes over again."
  @spec delete(Scope.t(), String.t()) :: :ok
  def delete(%Scope{} = scope, merchant_key) do
    from(i in Icon, where: i.user_id == ^scope.user.id and i.merchant_key == ^merchant_key)
    |> Repo.delete_all()

    :ok
  end

  @doc """
  Downloads every catalogue entry that isn't already covered by an upload.

  Uploads and icons loaded from a user's URL are never overwritten — the user
  picked them deliberately, and a refetch shouldn't silently replace them with a
  32px favicon. Previously fetched catalogue icons *are* refreshed, which is the
  point of running this again.

  Returns `%{stored: n, skipped: n, errors: [{merchant_key, reason}]}`.
  """
  @spec fetch_catalog(Scope.t()) :: %{
          stored: non_neg_integer(),
          skipped: non_neg_integer(),
          errors: [{String.t(), term()}]
        }
  def fetch_catalog(%Scope{} = scope) do
    uploaded =
      scope
      |> list()
      |> Enum.filter(fn {_key, icon} -> icon.source in ["upload", "url"] end)
      |> MapSet.new(fn {key, _icon} -> key end)

    Catalog.urls()
    |> Enum.reduce(%{stored: 0, skipped: 0, errors: []}, fn {key, url}, acc ->
      if MapSet.member?(uploaded, key) do
        %{acc | skipped: acc.skipped + 1}
      else
        case fetch_one(scope, key, url) do
          :ok -> %{acc | stored: acc.stored + 1}
          {:error, reason} -> %{acc | errors: [{key, reason} | acc.errors]}
        end
      end
    end)
    |> then(&%{&1 | errors: Enum.reverse(&1.errors)})
  end

  @doc """
  Loads the logo of the website at `url` (scheme optional) for `merchant_key`.

  If `url` itself is an image, that is stored. Otherwise the page's
  `<link rel="apple-touch-icon">` and `<link rel="icon">` entries are tried,
  larger ones first, then `/apple-touch-icon.png` and `/favicon.ico` of the
  site. Returns the URL of the stored image, or `{:error, :no_icon}` when no
  candidate is a valid image.
  """
  @spec fetch_from_url(Scope.t(), String.t(), String.t()) ::
          {:ok, String.t()} | {:error, term()}
  def fetch_from_url(%Scope{} = scope, merchant_key, url) do
    with {:ok, url} <- normalize_url(url) do
      candidates =
        case IconSource.impl().fetch(url) do
          {:ok, %{body: body, content_type: content_type}} ->
            if validate_image(body, content_type) == :ok,
              do: [{url, body, content_type}],
              else: icon_links(url, body) ++ fallback_icons(url)

          {:error, _reason} ->
            fallback_icons(url)
        end

      Enum.find_value(candidates, {:error, :no_icon}, &store_candidate(scope, merchant_key, &1))
    end
  end

  defp normalize_url(url) do
    url = String.trim(url || "")

    cond do
      url == "" -> {:error, :invalid_url}
      String.match?(url, ~r{^https?://}i) -> {:ok, url}
      String.contains?(url, "://") -> {:error, :invalid_url}
      true -> {:ok, "https://" <> url}
    end
  end

  # Icon URLs declared in the page's <link> tags: apple-touch icons first, then
  # the others by their largest declared size.
  defp icon_links(page_url, html) do
    ~r/<link\b[^>]*>/i
    |> Regex.scan(html)
    |> Enum.map(fn [tag] -> link_attributes(tag) end)
    |> Enum.filter(&(icon_kind(&1) != nil and &1["href"] not in [nil, ""]))
    |> Enum.sort_by(&{icon_kind(&1) != :touch, -icon_size(&1["sizes"])})
    |> Enum.map(&absolute_url(page_url, &1["href"]))
  end

  defp icon_kind(attrs) do
    rel = attrs |> Map.get("rel", "") |> String.downcase() |> String.split()

    cond do
      Enum.any?(rel, &String.starts_with?(&1, "apple-touch-icon")) -> :touch
      "icon" in rel -> :icon
      true -> nil
    end
  end

  defp link_attributes(tag) do
    ~r/([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/
    |> Regex.scan(tag)
    |> Map.new(fn [_, name | values] ->
      value = Enum.find(values, "", &(&1 != ""))
      {String.downcase(name), String.replace(value, "&amp;", "&")}
    end)
  end

  # "any" (SVG) counts as large; "32x32 16x16" counts its largest entry.
  defp icon_size(nil), do: 0

  defp icon_size(sizes) do
    sizes
    |> String.downcase()
    |> String.split()
    |> Enum.map(fn
      "any" ->
        1024

      size ->
        case Integer.parse(size) do
          {width, _rest} -> width
          :error -> 0
        end
    end)
    |> Enum.max(fn -> 0 end)
  end

  defp fallback_icons(page_url) do
    Enum.map(["/apple-touch-icon.png", "/favicon.ico"], &absolute_url(page_url, &1))
  end

  defp absolute_url(base, href), do: base |> URI.merge(href) |> URI.to_string()

  defp store_candidate(scope, merchant_key, {url, body, content_type}) do
    case upsert(scope, merchant_key, %{
           data: body,
           content_type: content_type,
           source: "url",
           source_url: url
         }) do
      {:ok, _icon} -> {:ok, url}
      {:error, _changeset} -> nil
    end
  end

  defp store_candidate(scope, merchant_key, url) do
    with {:ok, %{body: body, content_type: content_type}} <- IconSource.impl().fetch(url),
         :ok <- validate_image(body, content_type) do
      store_candidate(scope, merchant_key, {url, body, content_type})
    else
      _ -> nil
    end
  end

  defp fetch_one(scope, merchant_key, url) do
    with {:ok, %{body: body, content_type: content_type}} <- IconSource.impl().fetch(url),
         :ok <- validate_image(body, content_type),
         {:ok, _icon} <-
           upsert(scope, merchant_key, %{
             data: body,
             content_type: content_type,
             source: "fetch",
             source_url: url
           }) do
      :ok
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp upsert(%Scope{} = scope, merchant_key, attrs) do
    existing = Repo.get_by(Icon, user_id: scope.user.id, merchant_key: merchant_key)

    (existing || %Icon{user_id: scope.user.id, merchant_key: merchant_key})
    |> Icon.changeset(attrs)
    |> Repo.insert_or_update()
  end

  ## Validation

  @doc """
  Accepts `data` only if it really is one of the supported image formats.

  The declared content type is checked *and* the leading bytes, because the
  observed failure is a bot-protected site answering 200 with an HTML page —
  and a lying `content-type` header would sail past a header-only check.
  """
  @spec validate_image(binary(), String.t()) :: :ok | {:error, term()}
  def validate_image(data, content_type) when is_binary(data) do
    cond do
      byte_size(data) == 0 -> {:error, :empty}
      byte_size(data) > Icon.max_bytes() -> {:error, {:too_large, byte_size(data)}}
      content_type not in Icon.content_types() -> {:error, {:unsupported_type, content_type}}
      not image_bytes?(data) -> {:error, :not_an_image}
      true -> :ok
    end
  end

  def validate_image(_data, _content_type), do: {:error, :empty}

  # Magic numbers for the formats we accept. SVG is text, so it gets a prefix
  # check after leading whitespace instead.
  defp image_bytes?(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: true
  defp image_bytes?(<<0xFF, 0xD8, 0xFF, _::binary>>), do: true
  defp image_bytes?(<<"GIF87a", _::binary>>), do: true
  defp image_bytes?(<<"GIF89a", _::binary>>), do: true
  defp image_bytes?(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: true
  # ICO/CUR: reserved 0x0000, type 1 or 2, then the image count.
  defp image_bytes?(<<0x00, 0x00, t, 0x00, n, _::binary>>) when t in [1, 2] and n > 0, do: true

  defp image_bytes?(data) do
    trimmed = data |> binary_part(0, min(byte_size(data), 512)) |> String.trim_leading()

    String.starts_with?(trimmed, "<svg") or String.starts_with?(trimmed, "<?xml")
  end
end
