defmodule FinanceWeb.RecipientLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.Recipients

  setup :register_and_log_in_user

  test "adds, edits and deletes a recipient", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/payments/recipients")
    assert has_element?(view, "#recipients-empty")

    view |> element("#new-recipient") |> render_click()

    view
    |> element("#recipient-form")
    |> render_submit(%{
      "recipient" => %{"name" => "Stadtwerke", "iban" => "DE02120300000000202051"}
    })

    [recipient] = Recipients.list(scope)
    assert has_element?(view, "#recipient-#{recipient.id}", "Stadtwerke")

    view |> element("#recipient-#{recipient.id} button[phx-click=edit]") |> render_click()

    view
    |> element("#recipient-form")
    |> render_submit(%{"recipient" => %{"name" => "Stadtwerke Köln"}})

    assert has_element?(view, "#recipient-#{recipient.id}", "Stadtwerke Köln")

    view |> element("#recipient-#{recipient.id} button[phx-click=delete]") |> render_click()
    assert Recipients.list(scope) == []
  end
end
