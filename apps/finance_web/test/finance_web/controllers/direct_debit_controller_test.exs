defmodule FinanceWeb.DirectDebitControllerTest do
  use FinanceWeb.ConnCase, async: false

  alias Finance.Accounts
  alias Finance.DirectDebits

  setup :register_and_log_in_user

  test "downloads the drafts as pain.008 and marks them exported", %{conn: conn, scope: scope} do
    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Vermietung",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    {:ok, mandate} =
      DirectDebits.create_mandate(scope, %{
        "creditor_id" => "DE98ZZZ09999999999",
        "mandate_reference" => "M-2024-001",
        "debtor_name" => "Max Mustermann",
        "debtor_iban" => "DE02120300000000202051",
        "mandate_date" => "2024-01-15"
      })

    {:ok, _collection} =
      DirectDebits.create_collection(scope, %{
        "account_id" => account.id,
        "mandate_id" => mandate.id,
        "amount" => "120.50",
        "collection_date" => "2026-11-15",
        "remittance" => "Miete November"
      })

    conn = get(conn, ~p"/payments/direct-debits/export")

    assert get_resp_header(conn, "content-type") |> hd() =~ "application/xml"
    assert response(conn, 200) =~ "<MndtId>M-2024-001</MndtId>"

    assert [collection] = DirectDebits.list_collections(scope)
    assert collection.status == "exported"
  end

  test "returns 404 without drafts", %{conn: conn} do
    conn = get(conn, ~p"/payments/direct-debits/export")
    assert response(conn, 404) == "Keine Lastschriften zum Export."
  end
end
