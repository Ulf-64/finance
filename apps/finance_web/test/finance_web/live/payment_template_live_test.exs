defmodule FinanceWeb.PaymentTemplateLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Finance.PaymentTemplates
  alias Finance.Settings

  setup :register_and_log_in_user

  defp create_template(scope) do
    {:ok, template} =
      PaymentTemplates.create(scope, %{
        "name" => "Miete",
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850.00"
      })

    template
  end

  test "double click opens the editable form by default", %{conn: conn, scope: scope} do
    template = create_template(scope)
    expected = "/payments?template=#{template.id}"

    {:ok, view, _html} = live(conn, ~p"/payments/templates")

    assert has_element?(view, "#template-#{template.id}[phx-hook='DoubleClick']")

    assert {:error, {:live_redirect, %{to: ^expected}}} =
             view
             |> render_click("open-template", %{"id" => template.id})
  end

  test "double click opens the confirmation when enabled", %{conn: conn, scope: scope} do
    template = create_template(scope)
    {:ok, _} = Settings.update_settings(scope, %{"send_with_double_click" => "true"})
    expected = "/payments?template=#{template.id}&confirm=1"

    {:ok, view, _html} = live(conn, ~p"/payments/templates")

    assert {:error, {:live_redirect, %{to: ^expected}}} =
             view
             |> render_click("open-template", %{"id" => template.id})
  end

  test "creates a template in a group", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/payments/templates")
    assert has_element?(view, "#templates-empty")

    view
    |> element("#template-group-form")
    |> render_submit(%{"group" => %{"name" => "Wohnen"}})

    [group] = PaymentTemplates.list_groups(scope)
    assert has_element?(view, "#template-group-#{group.id}")

    view |> element("#new-template") |> render_click()

    view
    |> element("#payment-template-form")
    |> render_submit(%{
      "payment_template" => %{
        "name" => "Miete",
        "group_id" => to_string(group.id),
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850"
      }
    })

    [template] = PaymentTemplates.list(scope)
    assert has_element?(view, "#template-group-#{group.id} #template-#{template.id}")

    assert has_element?(
             view,
             "#template-#{template.id} a[href='/payments?template=#{template.id}']"
           )
  end

  test "shows validation errors", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/payments/templates")
    view |> element("#new-template") |> render_click()

    html =
      view
      |> element("#payment-template-form")
      |> render_submit(%{
        "payment_template" => %{"name" => "X", "creditor_name" => "Y", "creditor_iban" => "DE1"}
      })

    assert html =~ "gültige IBAN"
  end

  test "deleting a group keeps its templates", %{conn: conn, scope: scope} do
    {:ok, group} = PaymentTemplates.create_group(scope, %{"name" => "Wohnen"})

    {:ok, template} =
      PaymentTemplates.create(scope, %{
        "name" => "Miete",
        "group_id" => group.id,
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051"
      })

    {:ok, view, _html} = live(conn, ~p"/payments/templates")
    view |> element("#template-group-#{group.id} button", "Gruppe löschen") |> render_click()

    refute has_element?(view, "#template-group-#{group.id}")
    assert has_element?(view, "#template-group-none #template-#{template.id}")
  end
end
