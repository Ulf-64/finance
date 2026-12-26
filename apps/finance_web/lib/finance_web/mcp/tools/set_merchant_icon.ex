defmodule FinanceWeb.MCP.Tools.SetMerchantIcon do
  @moduledoc """
  Loads a merchant's logo from a website or image URL, like "Logo von URL
  laden" on /merchants, replacing any stored icon. Only offered to tokens with
  write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "set_merchant_icon",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}

  alias Finance.Merchants
  alias FinanceWeb.MCP.Helpers
  alias FinanceWeb.MerchantIcon

  schema do
    field(:merchant, :string,
      required: true,
      description:
        "Merchant as written on a booking (payee, e.g. \"ROSSMANN 1137 MUELHEIM\") or its " <>
          "merchant key (e.g. \"ROSSMANN\"); bank logos use \"bank:<bank name>\""
    )

    field(:url, :string,
      required: true,
      description:
        "Website (its apple-touch icon or favicon is used) or direct image URL; " <>
          "scheme optional, public addresses only"
    )
  end

  @impl true
  def execute(%{merchant: merchant, url: url}, frame) do
    case merchant_key(merchant) do
      nil ->
        Helpers.error("no merchant name found in #{inspect(merchant)}", frame)

      key ->
        case Merchants.fetch_from_url(Helpers.scope(frame), key, url) do
          {:ok, icon_url} -> Helpers.reply(%{merchant: key, icon_url: icon_url}, frame)
          {:error, reason} -> Helpers.error(message(reason), frame)
        end
    end
  end

  # Bank keys are stored as given; anything else is reduced to the merchant
  # key the booking list uses, so "Rossmann" and "ROSSMANN 1137" both hit
  # "ROSSMANN".
  defp merchant_key("bank:" <> _ = key),
    do: MerchantIcon.bank_key(String.trim_leading(key, "bank:"))

  defp merchant_key(name), do: MerchantIcon.key(%{payee: name, payer: nil})

  defp message(:invalid_url), do: "invalid URL, expected a http(s) website or image address"
  defp message(:private_address), do: "URL points to a private address"
  defp message(:nxdomain), do: "host not found"

  defp message(:no_icon),
    do: "no usable icon found at that address (the site may block automated requests)"

  defp message(reason), do: "could not load icon: #{inspect(reason)}"
end
