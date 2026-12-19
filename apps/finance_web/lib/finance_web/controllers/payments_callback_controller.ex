defmodule FinanceWeb.PaymentsCallbackController do
  @moduledoc """
  Handles the bank redirect that ends a PSD2 payment authorization.

  The `state` is verified against the stored payment order, so a forged or
  stale callback cannot change somebody else's payment.
  """

  use FinanceWeb, :controller

  alias Finance.Payments

  def callback(conn, %{"state" => state} = params) do
    case params do
      %{"error" => error} ->
        conn
        |> put_flash(:error, authorization_error(error, params["error_description"]))
        |> redirect(to: ~p"/payments")

      _params ->
        case Payments.complete_authorization(conn.assigns.current_scope, state) do
          {:ok, order} ->
            conn
            |> put_flash(:info, confirmation(order))
            |> redirect(to: ~p"/payments")

          {:error, reason} ->
            conn
            |> put_flash(:error, error_message(reason))
            |> redirect(to: ~p"/payments")
        end
    end
  end

  def callback(conn, _params) do
    conn
    |> put_flash(:error, "Die Zahlungsfreigabe ist unvollständig. Bitte erneut starten.")
    |> redirect(to: ~p"/payments")
  end

  defp confirmation(order) do
    case order.status do
      status when status in ~w(ACCC ACSC ACWC ACSP ACCP ACPT) ->
        "Zahlung freigegeben — Status: #{order.status}"

      status when status in ~w(RJCT CNCL) ->
        "Die Bank hat die Zahlung abgelehnt (#{order.status})."

      status ->
        "Zahlung eingereicht — Status: #{status}"
    end
  end

  defp authorization_error("access_denied", description) when is_binary(description),
    do: "Zahlung abgebrochen: #{description}"

  defp authorization_error("access_denied", _description),
    do: "Die Freigabe wurde abgebrochen. Es wurde kein Geld überwiesen."

  defp authorization_error(code, _description) do
    "Die Bank hat die Freigabe abgelehnt (#{code}). Es wurde kein Geld überwiesen."
  end

  defp error_message(:unknown_state) do
    "Die Zahlung ist unbekannt oder abgelaufen. Bitte erneut starten."
  end

  defp error_message(reason), do: "Zahlung fehlgeschlagen: #{inspect(reason)}"
end
