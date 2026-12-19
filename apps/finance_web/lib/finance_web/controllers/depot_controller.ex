defmodule FinanceWeb.DepotController do
  use FinanceWeb, :controller

  alias Finance.Depots
  alias Finance.Exports.Holdings

  @doc "Sends all holdings of the user's depots as `csv` or `xlsx`; other formats get a 404."
  def export(conn, %{"format" => format}) when format in ["csv", "xlsx"] do
    depots = Depots.list_depots(conn.assigns.current_scope)

    {body, content_type} =
      case format do
        "csv" ->
          {Holdings.csv(depots), "text/csv; charset=utf-8"}

        "xlsx" ->
          {Holdings.xlsx(depots),
           "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"}
      end

    filename = "depot-#{Date.to_iso8601(Date.utc_today())}.#{format}"

    conn
    |> put_resp_content_type(content_type, nil)
    |> put_resp_header("content-disposition", ~s|attachment; filename="#{filename}"|)
    |> send_resp(200, body)
  end

  def export(conn, _params), do: send_resp(conn, 404, "Unknown export format")
end
