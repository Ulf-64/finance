defmodule Finance.Merchants.Icon do
  @moduledoc """
  A stored logo for one merchant key.

  `merchant_key` is opaque here on purpose: deciding what counts as a merchant
  is a presentation concern (`FinanceWeb.MerchantIcon.key/1`), and this context
  only has to persist and serve the bytes.
  """
  use Ecto.Schema
  import Ecto.Changeset

  # Deliberately narrow. Anything not on this list is refused rather than
  # stored, because the observed failure mode is a server answering 200 with an
  # HTML page (bot protection) — see `Finance.Merchants.validate_image/2`.
  @content_types ~w(image/png image/jpeg image/gif image/webp image/svg+xml
                    image/x-icon image/vnd.microsoft.icon)

  # upload: a file the user picked; url: fetched from a URL the user typed;
  # fetch: fetched from the catalogue.
  @sources ~w(upload url fetch)

  # A logo is a few KB. The cap is far above that and only exists so a
  # misdirected fetch can't stream a video into the database.
  @max_bytes 512_000

  schema "merchant_icons" do
    field :merchant_key, :string
    field :content_type, :string
    field :data, :binary
    field :byte_size, :integer
    field :source, :string
    field :source_url, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  def content_types, do: @content_types
  def max_bytes, do: @max_bytes

  @doc """
  `user_id` and `merchant_key` are set when building the struct, never cast.
  """
  def changeset(icon, attrs) do
    icon
    |> cast(attrs, [:content_type, :data, :source, :source_url])
    |> put_byte_size()
    |> validate_required([:content_type, :data, :source])
    |> validate_inclusion(:content_type, @content_types)
    |> validate_inclusion(:source, @sources)
    |> validate_number(:byte_size, greater_than: 0, less_than_or_equal_to: @max_bytes)
    |> unique_constraint([:user_id, :merchant_key])
  end

  defp put_byte_size(changeset) do
    case get_field(changeset, :data) do
      data when is_binary(data) -> put_change(changeset, :byte_size, byte_size(data))
      _ -> changeset
    end
  end
end
