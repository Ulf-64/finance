defmodule FinanceWeb.MoneyMoneyImportLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Exqlite.Sqlite3

  setup :register_and_log_in_user

  test "renders the MoneyMoney database import form", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/transactions/import/moneymoney")

    assert html =~ "MoneyMoney-Datenbank importieren"
    assert html =~ "MoneyMoney-Datenbankpasswort"
    assert html =~ "Nicht importiert werden Budgets"
  end

  test "imports an empty MoneyMoney database through the upload form", %{conn: conn} do
    path = empty_database()
    on_exit(fn -> File.rm(path) end)

    {:ok, view, _html} = live(conn, ~p"/transactions/import/moneymoney")

    file =
      file_input(view, "#money-money-import-form", :database, [
        %{
          name: "MoneyMoney.sqlite",
          content: File.read!(path),
          type: "application/x-sqlite3"
        }
      ])

    render_upload(file, "MoneyMoney.sqlite")

    assert render_submit(view, "import", %{}) =~ "wird importiert"

    html = wait_for_result(view, "MoneyMoney-Schema-Version 220")
    assert html =~ "0"
    assert html =~ "Umsätze importiert"
  end

  defp wait_for_result(view, text, attempts \\ 50) do
    html = render(view)

    cond do
      html =~ text ->
        html

      attempts == 0 ->
        html

      true ->
        Process.sleep(50)
        wait_for_result(view, text, attempts - 1)
    end
  end

  defp empty_database do
    path =
      Path.join(
        System.tmp_dir!(),
        "money_money_empty_#{System.unique_integer([:positive])}.sqlite"
      )

    {:ok, conn} = Sqlite3.open(path, mode: [:readwrite, :create])

    statements = [
      "CREATE TABLE banks (rowid INTEGER PRIMARY KEY, name TEXT, bankcode TEXT)",
      "CREATE TABLE account_groups (rowid INTEGER PRIMARY KEY, name TEXT, group_key INTEGER, sort INTEGER, icon TEXT, expanded INTEGER, sidebar INTEGER, perspective TEXT)",
      "CREATE TABLE accounts (rowid INTEGER PRIMARY KEY, bank_key INTEGER, account TEXT, subaccount TEXT, bankcode TEXT, portfolio INTEGER, iban TEXT, bic TEXT, currency TEXT, name TEXT, owner TEXT, kind INTEGER, type INTEGER, sort INTEGER, icon TEXT, overdraft_limit REAL, available_funds REAL, initial_balance REAL, perspective TEXT, group_key INTEGER, error TEXT)",
      "CREATE TABLE category_groups (rowid INTEGER PRIMARY KEY, name TEXT, group_key INTEGER, sort INTEGER, color TEXT, expanded INTEGER, currency TEXT, perspective TEXT)",
      "CREATE TABLE categories (rowid INTEGER PRIMARY KEY, name TEXT, type INTEGER, perspective TEXT, group_key INTEGER, sort INTEGER, color TEXT, rules TEXT, apply_to_account INTEGER, currency TEXT, is_valid_sum INTEGER)",
      "CREATE TABLE transactions (rowid INTEGER PRIMARY KEY, local_account_key INTEGER, amount REAL, currency TEXT, timestamp INTEGER, value_timestamp INTEGER, pn TEXT, eref TEXT, mref TEXT, kref TEXT, cred TEXT, dept TEXT, rtcd TEXT, rtrn TEXT, ocmt REAL, ocmt_cur TEXT, chgs REAL, chgs_cur TEXT, coam REAL, coam_cur TEXT, oamt REAL, oamt_cur TEXT, exch REAL, abwe TEXT, abwa TEXT, seq TEXT, comment TEXT, booked INTEGER, nopretty INTEGER, unformatted_type TEXT, unformatted_name TEXT, unformatted_purpose TEXT, identifier TEXT, name TEXT, visited INTEGER, checkmark INTEGER, splitted INTEGER, split_key INTEGER, reverse_key INTEGER, category_key INTEGER, attachment TEXT)",
      "CREATE TABLE securities (rowid INTEGER PRIMARY KEY, account_key INTEGER, ident TEXT, isin TEXT, wpn TEXT, symbol TEXT, quantity REAL, quantity_cur TEXT, amount REAL, amount_cur TEXT, ocmt REAL, ocmt_cur TEXT, purchase REAL, purchase_cur TEXT, price REAL, price_cur TEXT, exch REAL, trade_date INTEGER, purchase_tsp INTEGER, market TEXT, comment TEXT, visited INTEGER, deleted INTEGER, asset_class INTEGER)",
      "CREATE TABLE recipients (rowid INTEGER PRIMARY KEY, local_account_key INTEGER, name TEXT, owner TEXT, account TEXT, subaccount TEXT, bankcode TEXT, iban TEXT, bic TEXT, type INTEGER)",
      "CREATE TABLE balance_chart (account_key INTEGER, currency TEXT, timestamp INTEGER, balance REAL)",
      "PRAGMA user_version = 220"
    ]

    try do
      Enum.each(statements, fn sql -> :ok = Sqlite3.execute(conn, sql) end)
      path
    after
      Sqlite3.close(conn)
    end
  end
end
