defmodule FinanceWeb.TaxControllerTest do
  use FinanceWeb.ConnCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Tax.Deductions

  setup :register_and_log_in_user

  setup %{scope: scope} do
    group = group_fixture(scope, "Spenden")
    :ok = Deductions.put_items(scope, %{group.id => "donations"})

    transaction_fixture(scope, %{
      group_id: group.id,
      booking_date: ~D[2025-11-20],
      value_date: ~D[2025-11-20],
      amount: "-40.00",
      payee: "Tierheim e.V."
    })

    :ok
  end

  test "GET /depots/steuern/export/xlsx sends the year as a workbook", %{conn: conn} do
    conn = get(conn, ~p"/depots/steuern/export/xlsx?jahr=2025")

    {:ok, files} = conn |> response(200) |> :zip.unzip([:memory])
    files = Map.new(files, fn {name, body} -> {to_string(name), body} end)
    assert files["xl/worksheets/sheet3.xml"] =~ "Tierheim e.V."
    assert conn |> get_resp_header("content-disposition") |> hd() =~ ~s(steuern-2025.xlsx")
  end

  test "GET /depots/steuern/export/csv sends the year as CSV", %{conn: conn} do
    conn = get(conn, ~p"/depots/steuern/export/csv?jahr=2025")

    assert response(conn, 200) =~ "Spenden und Mitgliedsbeiträge (§ 10b EStG);;;40,00"
    assert response_content_type(conn, :csv) =~ "charset=utf-8"
  end

  test "returns 404 for unknown formats", %{conn: conn} do
    assert conn |> get(~p"/depots/steuern/export/pdf") |> response(404)
  end
end
