defmodule FinanceWeb.TransactionControllerTest do
  use FinanceWeb.ConnCase, async: false

  setup :register_and_log_in_user

  alias Finance.Transactions

  defp create_transaction(scope, attrs) do
    base = %{
      booking_date: ~D[2026-01-15],
      value_date: ~D[2026-01-16],
      status: "Gebucht",
      payer: nil,
      payee: "Whatever",
      purpose: "p",
      transaction_type: "Lastschrift",
      iban: "DE89370400440532013000",
      amount: "-10.00",
      creditor_id: nil,
      mandate_reference: nil,
      customer_reference: nil
    }

    {:ok, t} = Transactions.create_transaction(scope, Map.merge(base, attrs))
    t
  end

  describe "GET /transactions.csv" do
    test "returns CSV with correct content-type and attachment header", %{
      conn: conn,
      scope: scope
    } do
      create_transaction(scope, %{payee: "Stadtwerke", purpose: "Strom"})

      conn = get(conn, ~p"/transactions.csv")

      assert response_content_type(conn, :csv) =~ "charset=utf-8"

      assert get_resp_header(conn, "content-disposition")
             |> hd()
             |> String.starts_with?(~s|attachment; filename="transactions-|)

      body = response(conn, 200)
      assert body =~ "Buchungsdatum;Wertstellung"
      assert body =~ "Stadtwerke"
      assert body =~ "Strom"
    end

    test "exports split parts instead of the parent", %{conn: conn, scope: scope} do
      parent =
        create_transaction(scope, %{
          payee: "Supermarkt",
          purpose: "Einkauf",
          amount: "-100.00"
        })

      {:ok, _} = Transactions.split_transaction(parent, %{"amount" => "60.00"})

      body = get(conn, ~p"/transactions.csv") |> response(200)

      assert body =~ ";-60;"
      assert body =~ ";-40;"
      refute body =~ ";-100;"
    end

    test "respects the group_id filter", %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")

      _matching = create_transaction(scope, %{payee: "Edeka", group_id: food.id, purpose: "p1"})
      _other = create_transaction(scope, %{payee: "REWE", purpose: "p2"})

      body = get(conn, ~p"/transactions.csv?group_id=#{food.id}") |> response(200)

      assert body =~ "Edeka"
      refute body =~ "REWE"
    end

    test "respects the from / to date filter", %{conn: conn, scope: scope} do
      _early =
        create_transaction(scope, %{payee: "Early", booking_date: ~D[2026-01-15], purpose: "a"})

      _middle =
        create_transaction(scope, %{payee: "Middle", booking_date: ~D[2026-02-15], purpose: "b"})

      _late =
        create_transaction(scope, %{payee: "Late", booking_date: ~D[2026-03-15], purpose: "c"})

      body =
        get(conn, ~p"/transactions.csv?from=2026-02-01&to=2026-02-28") |> response(200)

      assert body =~ "Middle"
      refute body =~ "Early"
      refute body =~ "Late"
    end

    test "respects the search filter", %{conn: conn, scope: scope} do
      _hit = create_transaction(scope, %{payee: "Edeka", purpose: "Einkauf"})
      _miss = create_transaction(scope, %{payee: "REWE", purpose: "shopping"})

      body = get(conn, ~p"/transactions.csv?q=edeka") |> response(200)

      assert body =~ "Edeka"
      refute body =~ "REWE"
    end

    test "returns an empty body (no header) when no transactions match", %{conn: conn} do
      assert response(get(conn, ~p"/transactions.csv"), 200) == ""
    end

    test "ignores garbage filter values gracefully", %{conn: conn, scope: scope} do
      create_transaction(scope, %{payee: "Stadtwerke", purpose: "x"})

      body =
        get(conn, ~p"/transactions.csv?group_id=NaN&from=notadate&to=&q=") |> response(200)

      assert body =~ "Stadtwerke"
    end
  end

  describe "GET /transactions/export/:format" do
    setup %{scope: scope} do
      {:ok, account} =
        Finance.Accounts.create_account(scope, %{name: "Giro", iban: "DE12500105170648489890"})

      create_transaction(scope, %{payee: "Stadtwerke", purpose: "Strom", account_id: account.id})
      create_transaction(scope, %{payee: "REWE", purpose: "Einkauf", account_id: account.id})
      :ok
    end

    for {format, extension, content_type} <- [
          {"csv", "csv", "text/csv"},
          {"xlsx", "xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"},
          {"ofx", "ofx", "application/x-ofx"},
          {"mt940", "sta", "text/plain"},
          {"camt053", "xml", "application/xml"}
        ] do
      test "#{format} is sent as a .#{extension} attachment", %{conn: conn} do
        conn = get(conn, ~p"/transactions/export/#{unquote(format)}")

        assert response(conn, 200) != ""
        assert conn |> get_resp_header("content-type") |> hd() =~ unquote(content_type)

        assert conn |> get_resp_header("content-disposition") |> hd() =~
                 ~r/filename="transactions-\d{4}-\d{2}-\d{2}\.#{unquote(extension)}"/
      end
    end

    test "statement formats respect the filter", %{conn: conn} do
      body = get(conn, ~p"/transactions/export/camt053?q=stadtwerke") |> response(200)

      assert body =~ "<IBAN>DE12500105170648489890</IBAN>"
      assert body =~ "Stadtwerke"
      refute body =~ "REWE"
    end

    test "returns 404 for unknown formats", %{conn: conn} do
      assert get(conn, ~p"/transactions/export/pdf") |> response(404)
    end
  end
end
