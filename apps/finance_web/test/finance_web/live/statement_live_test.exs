defmodule FinanceWeb.StatementLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Statements

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  defp upload(view, name \\ "auszug.pdf") do
    file_input(view, "#statement-upload-form", :pdf, [
      %{name: name, content: @pdf, type: "application/pdf"}
    ])
  end

  defp statement_fixture(scope, name \\ "auszug.pdf", content \\ @pdf) do
    {:ok, statement} =
      Statements.create(scope, %{}, %{
        filename: name,
        content_type: "application/pdf",
        data: content
      })

    statement
  end

  test "uploads a PDF and shows it in the archive", %{conn: conn, scope: scope} do
    {:ok, view, html} = live(conn, ~p"/statements")

    assert html =~ "Noch keine Kontoauszüge"

    file = upload(view)
    assert render_upload(file, "auszug.pdf") =~ "auszug.pdf"

    html = render_submit(view, "upload", %{})
    assert html =~ "gespeichert"

    assert [statement] = Statements.list(scope)
    assert has_element?(view, "#statement-#{statement.id}")
    assert render(view) =~ "auszug"
  end

  test "shows a preview and deletes a statement", %{conn: conn, scope: scope} do
    statement = statement_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/statements")

    view |> element("#preview-statement-#{statement.id}") |> render_click()
    assert has_element?(view, "#statement-preview")
    assert has_element?(view, "iframe[src='/statements/#{statement.id}/file']")

    view
    |> element("button[phx-click='delete'][phx-value-id='#{statement.id}']")
    |> render_click()

    refute has_element?(view, "#statement-#{statement.id}")
    assert Statements.list(scope) == []
  end

  test "skips a duplicate upload", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/statements")

    file = upload(view)
    render_upload(file, "auszug.pdf")
    render_submit(view, "upload", %{})

    file = upload(view)
    render_upload(file, "auszug.pdf")
    html = render_submit(view, "upload", %{})

    assert html =~ "übersprungen"
    assert length(Statements.list(scope)) == 1
  end

  test "edits the display name and date inline", %{conn: conn, scope: scope} do
    statement = statement_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/statements")

    view
    |> element(
      "button[phx-click='edit_field'][phx-value-id='#{statement.id}'][phx-value-field='name']"
    )
    |> render_click()

    view
    |> form("#statement-#{statement.id} form", %{
      "statement_id" => statement.id,
      "field" => "name",
      "value" => "Januar 2026"
    })
    |> render_submit()

    assert Statements.get!(scope, statement.id).name == "Januar 2026"
    assert render(view) =~ "Januar 2026"

    view
    |> element(
      "button[phx-click='edit_field'][phx-value-id='#{statement.id}'][phx-value-field='statement_date']"
    )
    |> render_click()

    view
    |> form("#statement-#{statement.id} form", %{
      "statement_id" => statement.id,
      "field" => "statement_date",
      "value" => "2026-01-31"
    })
    |> render_submit()

    assert Statements.get!(scope, statement.id).statement_date == ~D[2026-01-31]
  end

  test "marks one or all statements as read", %{conn: conn, scope: scope} do
    first = statement_fixture(scope, "a.pdf", @pdf <> "a")
    second = statement_fixture(scope, "b.pdf", @pdf <> "b")

    {:ok, view, html} = live(conn, ~p"/statements")

    assert html =~ "2 ungelesene Auszüge"

    view |> element("#read-statement-#{first.id}") |> render_click()

    assert Statements.get!(scope, first.id).visited
    refute Statements.get!(scope, second.id).visited
    assert render(view) =~ "1 ungelesener Auszug"

    view |> element("#mark-all-read") |> render_click()

    assert Statements.unvisited_count(scope) == 0
    refute has_element?(view, "#statement-unread-banner")
  end

  test "opening a statement in a new tab marks it as read", %{conn: conn, scope: scope} do
    first = statement_fixture(scope, "a.pdf", @pdf <> "a")
    second = statement_fixture(scope, "b.pdf", @pdf <> "b")

    {:ok, view, _html} = live(conn, ~p"/statements")

    view |> element("#open-statement-#{first.id}") |> render_click()
    assert Statements.get!(scope, first.id).visited

    view |> element("#open-thumbnail-#{second.id}") |> render_click()
    assert Statements.get!(scope, second.id).visited
    refute has_element?(view, "#statement-unread-banner")
  end

  test "opening from the preview keeps the link to the file", %{conn: conn, scope: scope} do
    statement = statement_fixture(scope)
    {:ok, view, _html} = live(conn, ~p"/statements")

    view |> element("#preview-statement-#{statement.id}") |> render_click()

    assert has_element?(
             view,
             "#open-preview[href='/statements/#{statement.id}/file'][target=_blank]"
           )
  end

  test "moves a statement", %{conn: conn, scope: scope} do
    first = statement_fixture(scope, "a.pdf", @pdf <> "a")
    second = statement_fixture(scope, "b.pdf", @pdf <> "b")

    {:ok, view, _html} = live(conn, ~p"/statements")

    view
    |> element("button[phx-click='move'][phx-value-id='#{second.id}'][phx-value-direction='up']")
    |> render_click()

    assert Enum.map(Statements.list(scope), & &1.id) == [second.id, first.id]
  end
end
