defmodule FinanceWeb.PaymentsCallbackControllerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Banking.Stub
  alias Finance.Payments
  alias Finance.Repo

  setup :register_and_log_in_user

  setup %{scope: scope} do
    connection = bank_connection_fixture(scope)

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000"
      })

    account =
      account
      |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
      |> Repo.update!()

    {:ok, order} =
      Payments.create_transfer(scope, %{
        "account_id" => to_string(account.id),
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850.00",
        "payment_type" => "SEPA"
      })

    %{order: order}
  end

  test "refreshes the payment and returns to the list", %{conn: conn, order: order} do
    conn = get(conn, ~p"/payments/callback?state=#{order.state}")

    assert redirected_to(conn) == ~p"/payments"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Zahlung"

    refreshed = Repo.get!(Finance.Payments.PaymentOrder, order.id)
    assert refreshed.status == "ACSC"
  end

  test "reports a denied authorization without changing the status", %{conn: conn, order: order} do
    conn =
      get(
        conn,
        ~p"/payments/callback?state=#{order.state}&error=access_denied&error_description=Abgebrochen"
      )

    assert redirected_to(conn) == ~p"/payments"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "abgebrochen"
  end

  test "rejects an unknown state", %{conn: conn} do
    conn = get(conn, ~p"/payments/callback?state=does-not-exist")

    assert redirected_to(conn) == ~p"/payments"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "unbekannt"
  end

  test "reports a rejected payment", %{conn: conn, order: order} do
    Stub.put_fetch_payment(
      {:ok, %{status: "RJCT", final_status: true, status_reason: "Abgelehnt", raw: %{}}}
    )

    conn = get(conn, ~p"/payments/callback?state=#{order.state}")

    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "abgelehnt"
  end
end
