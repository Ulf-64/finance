defmodule FinanceWeb.DirectDebitController do
  use FinanceWeb, :controller

  alias Finance.DirectDebits
  alias Finance.Exports.Pain008

  @doc """
  Downloads the draft collections as a pain.008 file and marks them exported.

  PSD2 cannot submit direct debits, so the file has to be handed to the bank.
  """
  def export(conn, _params) do
    scope = conn.assigns.current_scope
    collections = DirectDebits.list_draft_collections(scope)

    case Pain008.export(collections) do
      {:ok, xml} ->
        DirectDebits.mark_exported(scope, collections)

        conn
        |> put_resp_content_type("application/xml; charset=utf-8", nil)
        |> put_resp_header("content-disposition", ~s|attachment; filename="#{filename()}"|)
        |> send_resp(200, xml)

      {:error, :missing_creditor_account} ->
        send_resp(
          conn,
          422,
          "Lastschriften ohne Auftraggeberkonto können nicht exportiert werden."
        )

      {:error, _reason} ->
        send_resp(conn, 404, "Keine Lastschriften zum Export.")
    end
  end

  defp filename do
    "lastschriften-#{Date.utc_today() |> Date.to_iso8601()}.xml"
  end
end
