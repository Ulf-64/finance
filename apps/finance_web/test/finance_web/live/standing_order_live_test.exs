defmodule FinanceWeb.StandingOrderLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Repo
  alias Finance.StandingOrders

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = bank_connection_fixture(scope)

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "1000"
      })

    account =
      account
      |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
      |> Repo.update!()

    %{account: account}
  end

  test "creates a standing order and previews the planned payments", %{
    conn: conn,
    scope: scope,
    account: account
  } do
    {:ok, view, _html} = live(conn, ~p"/payments/standing-orders")
    assert has_element?(view, "#standing-orders-empty")

    view |> element("#new-standing-order") |> render_click()

    next = Date.shift(Date.utc_today(), day: 1)

    view
    |> element("#standing-order-form")
    |> render_submit(%{
      "standing_order" => %{
        "account_id" => to_string(account.id),
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850",
        "interval" => "monthly",
        "next_due_on" => Date.to_iso8601(next)
      }
    })

    [order] = StandingOrders.list(scope)
    assert has_element?(view, "#standing-order-#{order.id}")
    assert has_element?(view, "#planned-#{order.id}-#{Date.to_iso8601(next)}")

    assert has_element?(
             view,
             "#planned-#{order.id}-#{Date.to_iso8601(Date.shift(next, month: 1))}"
           )
  end

  test "pauses a standing order and hides its planned payments", %{
    conn: conn,
    scope: scope,
    account: account
  } do
    {:ok, order} =
      StandingOrders.create(scope, %{
        "account_id" => account.id,
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850",
        "next_due_on" => Date.shift(Date.utc_today(), day: 1)
      })

    {:ok, view, _html} = live(conn, ~p"/payments/standing-orders")
    assert has_element?(view, "#planned-payments")

    view |> element("#standing-order-#{order.id} button", "Pausieren") |> render_click()

    refute StandingOrders.get!(scope, order.id).active
    refute has_element?(view, "#planned-payments")
  end

  test "shows bank orders read-only", %{conn: conn, scope: scope, account: account} do
    StandingOrders.import_bank(scope, account, [
      %{
        order_id: "ORDER-1",
        creditor_name: "Vermieter GmbH",
        creditor_iban: "DE02120300000000202051",
        creditor_bic: nil,
        amount: Decimal.new("850.00"),
        currency: "EUR",
        remittance: "Miete",
        end_to_end_id: nil,
        first_date: Date.shift(Date.utc_today(), day: 1),
        time_unit: "M",
        interval: 1,
        last_date: nil
      }
    ])

    [order] = StandingOrders.list(scope)
    {:ok, view, _html} = live(conn, ~p"/payments/standing-orders")

    assert has_element?(view, "#standing-order-#{order.id}-bank")
    refute has_element?(view, "#standing-order-#{order.id} button")
    assert has_element?(view, "#planned-payments")
  end
end
