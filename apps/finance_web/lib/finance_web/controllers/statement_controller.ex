defmodule FinanceWeb.StatementController do
  use FinanceWeb, :controller

  alias Finance.Statements

  @doc "Streams the archived PDF inline. Only the owner can read it."
  def file(conn, %{"id" => id}) do
    with %{} = statement <- Statements.get(conn.assigns.current_scope, id),
         {:ok, data} <- Statements.read(conn.assigns.current_scope, statement.id) do
      conn
      |> put_resp_content_type(statement.content_type || "application/pdf")
      |> put_resp_header(
        "content-disposition",
        ~s|inline; filename="#{safe_filename(statement.filename)}"|
      )
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, data)
    else
      _ -> send_resp(conn, 404, "Nicht gefunden")
    end
  end

  defp safe_filename(nil), do: "kontoauszug.pdf"

  defp safe_filename(filename) do
    String.replace(filename, ~r/["\r\n]/, "_")
  end

  # The app policy's object-src 'none' keeps browser PDF viewers from
  # rendering the file in the preview iframe.
  plug :drop_app_csp

  defp drop_app_csp(conn, _opts), do: delete_resp_header(conn, "content-security-policy")
end
