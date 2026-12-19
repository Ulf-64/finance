defmodule Finance.Merchants do
  @moduledoc """
  Stored merchant logos.

  Two ways in, and the order matters: `fetch_catalog/1` prefills the handful of
  chains with verified URLs, `store_upload/4` covers everything else and always
  wins over a fetched icon. That split exists because the sites resist
  automation — a browser (you) is the only reliable fetcher for the long tail.

  `merchant_key` is an opaque string here; `FinanceWeb.MerchantIcon.key/1` owns
  what a merchant is.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.Merchants.Catalog
  alias Finance.Merchants.Icon
  alias Finance.Merchants.IconSource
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

  Uploads are never overwritten — the user picked that file deliberately, and a
  refetch shouldn't silently replace it with a 32px favicon. Previously fetched
  icons *are* refreshed, which is the point of running this again.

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
      |> Enum.filter(fn {_key, icon} -> icon.source == "upload" end)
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
