defmodule FinanceWeb.MerchantIconController do
  @moduledoc """
  Serves a stored merchant logo.

  Scoped to the current user, so one account can't read another's uploads even
  though merchant keys are guessable.
  """
  use FinanceWeb, :controller

  alias Finance.Merchants

  def show(conn, %{"key" => key}) do
    case Merchants.fetch_data(conn.assigns.current_scope, key) do
      nil ->
        conn |> put_status(:not_found) |> text("not found")

      icon ->
        # The URL carries the icon's timestamp (see MerchantIcon.avatar/1), so
        # a replaced logo arrives under a new URL and this can be cached hard.
        conn
        |> put_resp_content_type(icon.content_type)
        |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
        # A stored SVG may carry scripts. Opened directly, it must not run
        # them on the app origin.
        |> put_resp_header(
          "content-security-policy",
          "default-src 'none'; style-src 'unsafe-inline'; sandbox"
        )
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_resp(200, icon.data)
    end
  end
end
