defmodule FinanceWeb.BankingCallbackController do
  @moduledoc """
  Handles the provider/bank redirect that ends the PSD2 authorization.

  The `state` is verified against the pending connection row, so a forged or
  stale callback cannot activate anybody else's connection.
  """

  use FinanceWeb, :controller

  alias Finance.Banking

  def callback(conn, %{"code" => code, "state" => state}) do
    case Banking.complete_auth(conn.assigns.current_scope, state, code) do
      {:ok, connection} ->
        conn
        |> put_flash(:info, "Bank verbunden. Die Konten werden jetzt synchronisiert.")
        |> redirect(to: after_auth_path(connection))

      {:error, reason} ->
        conn
        |> put_flash(:error, error_message(reason))
        |> redirect(to: ~p"/accounts")
    end
  end

  def callback(conn, %{"error" => error, "state" => state} = params) do
    description = params["error_description"] || error
    Banking.fail_auth(conn.assigns.current_scope, state, description)

    conn
    |> put_flash(:error, authorization_error(error, params["error_description"]))
    |> redirect(to: ~p"/accounts")
  end

  def callback(conn, _params) do
    conn
    |> put_flash(:error, "Die Autorisierung ist unvollständig. Bitte erneut starten.")
    |> redirect(to: ~p"/accounts")
  end

  # The setup wizard asks for this marker so the completion step is shown
  # after the external bank redirect.
  defp after_auth_path(%{id: id, metadata: %{"return_to" => "accounts_connect"}}) do
    ~p"/accounts/connect?#{[verbunden: id]}"
  end

  defp after_auth_path(_connection), do: ~p"/accounts"

  # Only `access_denied` is the user's decision. Every other code comes from the
  # bank or the provider, so calling it "abgebrochen" sends people looking for a
  # mistake they never made.
  defp authorization_error("access_denied", description) when is_binary(description),
    do: "Bankverbindung abgebrochen: #{description}"

  defp authorization_error("access_denied", _description),
    do: "Die Freigabe wurde abgebrochen."

  defp authorization_error(code, _description) do
    "Die Bank hat die Freigabe abgelehnt (#{code}). Das liegt in der Regel an der " <>
      "Bank selbst — bitte später erneut versuchen."
  end

  defp error_message(:unknown_state) do
    "Die Autorisierung ist abgelaufen oder unbekannt. Bitte erneut starten."
  end

  defp error_message(:already_connected) do
    "Für diese Bank besteht bereits eine aktive Verbindung."
  end

  defp error_message(reason) do
    "Bankverbindung fehlgeschlagen: #{inspect(reason)}"
  end
end
