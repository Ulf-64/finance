defmodule FinanceWeb.StatementControllerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Statements

  setup :register_and_log_in_user

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  test "serves the PDF to its owner", %{conn: conn, scope: scope} do
    {:ok, statement} =
      Statements.create(scope, %{}, %{
        filename: "auszug.pdf",
        content_type: "application/pdf",
        data: @pdf
      })

    conn = get(conn, ~p"/statements/#{statement.id}/file")

    assert response(conn, 200) == @pdf
    assert response_content_type(conn, :pdf) =~ "application/pdf"
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    # The app policy would keep the browser's PDF viewer out of the iframe.
    assert get_resp_header(conn, "content-security-policy") == []
  end

  test "does not serve another user's PDF", %{conn: conn} do
    other_scope = user_scope_fixture()

    {:ok, statement} =
      Statements.create(other_scope, %{}, %{
        filename: "auszug.pdf",
        content_type: "application/pdf",
        data: @pdf
      })

    conn = get(conn, ~p"/statements/#{statement.id}/file")

    assert response(conn, 404) == "Nicht gefunden"
  end
end
