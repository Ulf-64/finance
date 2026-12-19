defmodule FinanceWeb.DepotControllerTest do
  use FinanceWeb.ConnCase, async: true

  import Finance.DepotsFixtures

  setup :register_and_log_in_user

  setup %{scope: scope} do
    depot = depot_fixture(scope, %{name: "Comdirect"})
    holding_fixture(depot, %{name: "SAP SE", isin: "DE0007164600"})
    :ok
  end

  test "GET /depots/export/csv sends the holdings as CSV", %{conn: conn} do
    conn = get(conn, ~p"/depots/export/csv")

    body = response(conn, 200)
    assert response_content_type(conn, :csv) =~ "charset=utf-8"
    assert body =~ "Comdirect;SAP SE;DE0007164600"
    assert conn |> get_resp_header("content-disposition") |> hd() =~ ~r/depot-.*\.csv"/
  end

  test "GET /depots/export/xlsx sends a workbook", %{conn: conn} do
    conn = get(conn, ~p"/depots/export/xlsx")

    assert {:ok, _files} = conn |> response(200) |> :zip.unzip([:memory])
    assert conn |> get_resp_header("content-disposition") |> hd() =~ ~r/depot-.*\.xlsx"/
  end

  test "returns 404 for unknown formats", %{conn: conn} do
    assert get(conn, ~p"/depots/export/ofx") |> response(404)
  end

  test "only exports the current user's depots", %{conn: conn} do
    other = Finance.AccountsFixtures.user_scope_fixture()
    other |> depot_fixture(%{name: "Fremddepot"}) |> holding_fixture(%{name: "Fremd AG"})

    body = get(conn, ~p"/depots/export/csv") |> response(200)
    refute body =~ "Fremd"
  end
end
