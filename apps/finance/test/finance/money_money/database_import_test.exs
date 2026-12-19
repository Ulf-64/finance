defmodule Finance.MoneyMoney.DatabaseImportTest do
  use Finance.DataCase, async: false

  import Ecto.Query
  import Finance.AccountsFixtures

  alias Exqlite.Sqlite3
  alias Finance.{Account, Depot, Holding, Recipient, Repo, Rule, Transaction, TransactionGroup}
  alias Finance.MoneyMoney.DatabaseImport

  setup do
    user = user_fixture()

    path =
      Path.join(
        System.tmp_dir!(),
        "money_money_import_#{System.unique_integer([:positive])}.sqlite"
      )

    on_exit(fn -> File.rm(path) end)

    :ok = create_database(path)

    %{user: user, path: path}
  end

  test "imports accounts, categories, transactions, splits, securities and recipients", %{
    user: user,
    path: path
  } do
    assert {:ok, summary} = DatabaseImport.import(path, user_id: user.id)

    assert summary.schema_version == 220
    assert summary.account_groups == 2
    assert summary.category_groups == 2
    assert summary.accounts == 1
    assert summary.depots == 1
    assert summary.categories == 2
    assert summary.rules == 1
    assert summary.transactions == 2
    assert summary.split_parts == 2
    assert summary.holdings == 1
    assert summary.recipients == 1
    assert summary.skipped_transactions == 1
    assert summary.errors == []

    account = Repo.get_by!(Account, user_id: user.id, name: "Girokonto")
    assert account.iban == "DE89370400440532013000"
    assert account.bank == "Testbank"
    assert account.owner == "Jonas"
    assert account.type == "Girokonto"
    assert Decimal.equal?(account.balance, Decimal.new("1234.56"))
    assert account.balance_date == ~D[2026-11-02]
    assert account.external_id == "moneymoney:account:1"
    assert account.raw["bankcode"] == "12345678"

    depot = Repo.get_by!(Depot, user_id: user.id, name: "Depot")
    assert depot.bank == "Testbank"
    assert depot.external_id == "moneymoney:depot:2"

    category = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Lebensmittel")
    assert category.color == "#ff0000"
    assert category.apply_to_account_id == account.id
    assert category.raw["type"] == 0

    rule = Repo.get_by!(Rule, user_id: user.id, group_id: category.id)
    assert rule.expression == "name:REWE"

    normal = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:tx-1")
    assert Decimal.equal?(normal.amount, Decimal.new("-12.34"))
    assert normal.booking_date == ~D[2026-11-01]
    assert normal.payee == "REWE Markt"
    assert normal.purpose == "Einkauf"
    assert normal.transaction_type == "Kartenzahlung"
    assert normal.checked
    assert normal.group_id == category.id
    assert normal.notes == "Notiz"
    assert normal.creditor_id == "CD-1"
    assert normal.mandate_reference == "M-1"
    assert normal.customer_reference == "K-1"
    assert normal.end_to_end_reference == "E2E-1"
    assert Decimal.equal?(normal.original_amount, Decimal.new("12.34"))
    assert normal.original_currency == "EUR"
    assert normal.splitted == 0
    assert is_nil(normal.split_key)

    parent = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:tx-parent")
    assert parent.splitted == 1
    assert parent.split_key == parent.id

    part_a = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:tx-part-a")
    part_b = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:tx-part-b")
    assert part_a.splitted == 2
    assert part_a.split_key == parent.id
    assert part_b.splitted == 2
    assert part_b.split_key == parent.id
    assert part_a.group_id == category.id

    refute Repo.get_by(Transaction, user_id: user.id, external_id: "moneymoney:tx-portfolio")

    holding = Repo.get_by!(Holding, depot_id: depot.id)
    assert holding.name == "SAP SE"
    assert holding.isin == "DE0007164600"
    assert holding.wkn == "716460"
    assert Decimal.equal?(holding.quantity, Decimal.new("10"))
    assert Decimal.equal?(holding.purchase_price, Decimal.new("100"))
    assert Decimal.equal?(holding.current_price, Decimal.new("150"))
    assert holding.purchase_date == ~D[2026-11-01]
    assert holding.raw["asset_class"] == 1

    recipient = Repo.get_by!(Recipient, user_id: user.id)
    assert recipient.name == "Vermieter"
    assert recipient.iban == "DE89370400440532013001"
    assert recipient.raw["owner"] == "Vermieter GmbH"
  end

  test "re-import is idempotent for transactions and does not duplicate accounts", %{
    user: user,
    path: path
  } do
    assert {:ok, _summary} = DatabaseImport.import(path, user_id: user.id)
    assert {:ok, summary} = DatabaseImport.import(path, user_id: user.id)

    assert summary.transactions == 0
    assert summary.split_parts == 0
    assert Repo.aggregate(from(t in Transaction, where: t.user_id == ^user.id), :count, :id) == 4

    assert Repo.aggregate(from(a in Account, where: a.user_id == ^user.id), :count, :id) == 1

    assert Repo.aggregate(from(d in Depot, where: d.user_id == ^user.id), :count, :id) == 1

    assert Repo.aggregate(
             from(g in TransactionGroup, where: g.user_id == ^user.id),
             :count,
             :id
           ) == 2

    assert Repo.aggregate(from(h in Holding), :count, :id) == 1
  end

  test "keeps an invalid MoneyMoney rule but reports it", %{user: user, path: path} do
    :ok = update_category_rule(path, "name:(((")

    assert {:ok, summary} = DatabaseImport.import(path, user_id: user.id)

    assert summary.rules == 0
    assert Enum.any?(summary.warnings, &String.contains?(&1, "Regel für Lebensmittel"))
    assert Repo.get_by(TransactionGroup, user_id: user.id, name: "Lebensmittel")
  end

  ## Fixture

  defp create_database(path) do
    {:ok, conn} = Sqlite3.open(path, mode: [:readwrite, :create])

    try do
      create_schema(conn)
      insert_banks(conn)
      insert_account_groups(conn)
      insert_accounts(conn)
      insert_category_groups(conn)
      insert_categories(conn)
      insert_transactions(conn)
      insert_securities(conn)
      insert_recipients(conn)
      insert_balance_chart(conn)
      :ok = Sqlite3.execute(conn, "PRAGMA user_version = 220")
    after
      Sqlite3.close(conn)
    end
  end

  defp create_schema(conn) do
    statements = [
      """
      CREATE TABLE banks (rowid INTEGER PRIMARY KEY, name TEXT, bankcode TEXT)
      """,
      """
      CREATE TABLE account_groups (
        rowid INTEGER PRIMARY KEY, name TEXT, group_key INTEGER, sort INTEGER,
        icon TEXT, expanded INTEGER, sidebar INTEGER, perspective TEXT
      )
      """,
      """
      CREATE TABLE accounts (
        rowid INTEGER PRIMARY KEY, bank_key INTEGER, account TEXT, subaccount TEXT,
        bankcode TEXT, portfolio INTEGER, iban TEXT, bic TEXT, currency TEXT,
        name TEXT, owner TEXT, kind INTEGER, type INTEGER, sort INTEGER, icon TEXT,
        overdraft_limit REAL, available_funds REAL, initial_balance REAL,
        perspective TEXT, group_key INTEGER, error TEXT
      )
      """,
      """
      CREATE TABLE category_groups (
        rowid INTEGER PRIMARY KEY, name TEXT, group_key INTEGER, sort INTEGER,
        color TEXT, expanded INTEGER, currency TEXT, perspective TEXT
      )
      """,
      """
      CREATE TABLE categories (
        rowid INTEGER PRIMARY KEY, name TEXT, type INTEGER, perspective TEXT,
        group_key INTEGER, sort INTEGER, color TEXT, rules TEXT,
        apply_to_account INTEGER, currency TEXT, is_valid_sum INTEGER
      )
      """,
      """
      CREATE TABLE transactions (
        rowid INTEGER PRIMARY KEY, local_account_key INTEGER, amount REAL,
        currency TEXT, timestamp INTEGER, value_timestamp INTEGER, pn TEXT,
        eref TEXT, mref TEXT, kref TEXT, cred TEXT, dept TEXT, rtcd TEXT,
        rtrn TEXT, ocmt REAL, ocmt_cur TEXT, chgs REAL, chgs_cur TEXT,
        coam REAL, coam_cur TEXT, oamt REAL, oamt_cur TEXT, exch REAL,
        abwe TEXT, abwa TEXT, seq TEXT, comment TEXT, booked INTEGER,
        nopretty INTEGER, unformatted_type TEXT, unformatted_name TEXT,
        unformatted_purpose TEXT, identifier TEXT, name TEXT, visited INTEGER,
        checkmark INTEGER, splitted INTEGER, split_key INTEGER,
        reverse_key INTEGER, category_key INTEGER, attachment TEXT
      )
      """,
      """
      CREATE TABLE securities (
        rowid INTEGER PRIMARY KEY, account_key INTEGER, ident TEXT, isin TEXT,
        wpn TEXT, symbol TEXT, quantity REAL, quantity_cur TEXT, amount REAL,
        amount_cur TEXT, ocmt REAL, ocmt_cur TEXT, purchase REAL,
        purchase_cur TEXT, price REAL, price_cur TEXT, exch REAL,
        trade_date INTEGER, purchase_tsp INTEGER, market TEXT, comment TEXT,
        visited INTEGER, deleted INTEGER, asset_class INTEGER
      )
      """,
      """
      CREATE TABLE recipients (
        rowid INTEGER PRIMARY KEY, local_account_key INTEGER, name TEXT,
        owner TEXT, account TEXT, subaccount TEXT, bankcode TEXT, iban TEXT,
        bic TEXT, type INTEGER
      )
      """,
      """
      CREATE TABLE balance_chart (
        account_key INTEGER, currency TEXT, timestamp INTEGER, balance REAL
      )
      """
    ]

    Enum.each(statements, fn sql -> :ok = Sqlite3.execute(conn, sql) end)
  end

  defp insert_banks(conn) do
    insert(conn, "banks", %{"rowid" => 1, "name" => "Testbank", "bankcode" => "12345678"})
  end

  defp insert_account_groups(conn) do
    insert(conn, "account_groups", %{
      "rowid" => 1,
      "name" => "Privat",
      "sort" => 0,
      "expanded" => 1,
      "sidebar" => 1,
      "perspective" => "Privat"
    })

    insert(conn, "account_groups", %{
      "rowid" => 2,
      "name" => "Untergruppe",
      "group_key" => 1,
      "sort" => 1,
      "expanded" => 1,
      "sidebar" => 1,
      "perspective" => "Privat"
    })
  end

  defp insert_accounts(conn) do
    insert(conn, "accounts", %{
      "rowid" => 1,
      "bank_key" => 1,
      "account" => "123456",
      "bankcode" => "12345678",
      "portfolio" => 0,
      "iban" => "DE89370400440532013000",
      "bic" => "COBADEFFXXX",
      "currency" => "EUR",
      "name" => "Girokonto",
      "owner" => "Jonas",
      "kind" => 0,
      "type" => 0,
      "sort" => 0,
      "icon" => "wallet",
      "overdraft_limit" => 500.0,
      "available_funds" => 1000.0,
      "initial_balance" => 1000.0,
      "perspective" => "Privat",
      "group_key" => 1
    })

    insert(conn, "accounts", %{
      "rowid" => 2,
      "bank_key" => 1,
      "account" => "999999",
      "portfolio" => 1,
      "currency" => "EUR",
      "name" => "Depot",
      "group_key" => 1
    })
  end

  defp insert_category_groups(conn) do
    insert(conn, "category_groups", %{
      "rowid" => 1,
      "name" => "Alltag",
      "sort" => 0,
      "color" => "#00ff00",
      "expanded" => 1,
      "currency" => "EUR",
      "perspective" => "Privat"
    })

    insert(conn, "category_groups", %{
      "rowid" => 2,
      "name" => "Wohnen",
      "group_key" => 1,
      "sort" => 1,
      "expanded" => 1,
      "currency" => "EUR"
    })
  end

  defp insert_categories(conn) do
    insert(conn, "categories", %{
      "rowid" => 1,
      "name" => "Lebensmittel",
      "type" => 0,
      "group_key" => 1,
      "sort" => 0,
      "color" => "#ff0000",
      "rules" => "name:REWE",
      "apply_to_account" => 1,
      "currency" => "EUR"
    })

    insert(conn, "categories", %{
      "rowid" => 2,
      "name" => "Miete",
      "type" => 0,
      "group_key" => 2,
      "sort" => 1,
      "currency" => "EUR"
    })
  end

  defp insert_transactions(conn) do
    ts = DateTime.to_unix(~U[2026-11-01 12:00:00Z])

    insert(conn, "transactions", %{
      "rowid" => 1,
      "local_account_key" => 1,
      "amount" => -12.34,
      "currency" => "EUR",
      "timestamp" => ts,
      "value_timestamp" => ts,
      "name" => "REWE Markt",
      "unformatted_name" => "REWE SAGT DANKE",
      "unformatted_purpose" => "Einkauf",
      "unformatted_type" => "Kartenzahlung",
      "identifier" => "tx-1",
      "booked" => 1,
      "checkmark" => 1,
      "splitted" => 0,
      "split_key" => 1,
      "category_key" => 1,
      "eref" => "E2E-1",
      "mref" => "M-1",
      "kref" => "K-1",
      "cred" => "CD-1",
      "ocmt" => 12.34,
      "ocmt_cur" => "EUR",
      "comment" => "Notiz"
    })

    insert(conn, "transactions", %{
      "rowid" => 2,
      "local_account_key" => 1,
      "amount" => 100.0,
      "currency" => "EUR",
      "timestamp" => ts,
      "value_timestamp" => ts,
      "name" => "Split",
      "identifier" => "tx-parent",
      "booked" => 1,
      "splitted" => 1,
      "split_key" => 2
    })

    insert(conn, "transactions", %{
      "rowid" => 3,
      "local_account_key" => 1,
      "amount" => -60.0,
      "currency" => "EUR",
      "timestamp" => ts,
      "value_timestamp" => ts,
      "name" => "Teil A",
      "identifier" => "tx-part-a",
      "booked" => 1,
      "splitted" => 2,
      "split_key" => 2,
      "category_key" => 1
    })

    insert(conn, "transactions", %{
      "rowid" => 4,
      "local_account_key" => 1,
      "amount" => -40.0,
      "currency" => "EUR",
      "timestamp" => ts,
      "value_timestamp" => ts,
      "name" => "Teil B",
      "identifier" => "tx-part-b",
      "booked" => 1,
      "splitted" => 2,
      "split_key" => 2,
      "category_key" => 2
    })

    insert(conn, "transactions", %{
      "rowid" => 5,
      "local_account_key" => 2,
      "amount" => 50.0,
      "currency" => "EUR",
      "timestamp" => ts,
      "value_timestamp" => ts,
      "name" => "Depotumsatz",
      "identifier" => "tx-portfolio",
      "booked" => 1,
      "splitted" => 0,
      "split_key" => 5
    })
  end

  defp insert_securities(conn) do
    insert(conn, "securities", %{
      "rowid" => 1,
      "account_key" => 2,
      "ident" => "SAP SE",
      "isin" => "DE0007164600",
      "wpn" => "716460",
      "symbol" => "SAP",
      "quantity" => 10.0,
      "quantity_cur" => "EUR",
      "amount" => 0.0,
      "amount_cur" => "EUR",
      "purchase" => 100.0,
      "purchase_cur" => "EUR",
      "price" => 150.0,
      "price_cur" => "EUR",
      "purchase_tsp" => DateTime.to_unix(~U[2026-11-01 10:00:00Z]),
      "market" => "XETRA",
      "asset_class" => 1
    })
  end

  defp insert_recipients(conn) do
    insert(conn, "recipients", %{
      "rowid" => 1,
      "local_account_key" => 1,
      "name" => "Vermieter",
      "owner" => "Vermieter GmbH",
      "account" => "654321",
      "bankcode" => "12345678",
      "iban" => "DE89370400440532013001",
      "bic" => "COBADEFFXXX",
      "type" => 1
    })
  end

  defp insert_balance_chart(conn) do
    insert(conn, "balance_chart", %{
      "account_key" => 1,
      "currency" => "EUR",
      "timestamp" => DateTime.to_unix(~U[2026-11-02 00:00:00Z]),
      "balance" => 1234.56
    })
  end

  defp update_category_rule(path, rule) do
    {:ok, conn} = Sqlite3.open(path, mode: :readwrite)

    try do
      :ok =
        Sqlite3.execute(
          conn,
          "UPDATE categories SET rules = #{quote_value(rule)} WHERE rowid = 1"
        )

      :ok
    after
      Sqlite3.close(conn)
    end
  end

  defp insert(conn, table, attrs) do
    columns = attrs |> Map.keys() |> Enum.join(", ")
    values = attrs |> Map.values() |> Enum.map_join(", ", &quote_value/1)
    :ok = Sqlite3.execute(conn, "INSERT INTO #{table} (#{columns}) VALUES (#{values})")
  end

  defp quote_value(nil), do: "NULL"

  defp quote_value(value) when is_binary(value),
    do: "'" <> String.replace(value, "'", "''") <> "'"

  defp quote_value(value) when is_number(value), do: to_string(value)
end
