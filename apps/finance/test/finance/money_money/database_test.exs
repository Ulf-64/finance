defmodule Finance.MoneyMoney.DatabaseTest do
  use ExUnit.Case, async: false

  alias Exqlite.Sqlite3
  alias Finance.MoneyMoney.Database

  test "opens an encrypted MoneyMoney database with the right password" do
    if Finance.Database.cipher_available?() do
      path =
        Path.join(
          System.tmp_dir!(),
          "moneymoney_encrypted_#{System.unique_integer([:positive])}.sqlite"
        )

      on_exit(fn -> File.rm(path) end)

      {:ok, conn} = Sqlite3.open(path, mode: [:readwrite, :create])
      :ok = Sqlite3.execute(conn, "PRAGMA key = 'secret'")
      :ok = Sqlite3.execute(conn, "PRAGMA cipher_compatibility = 4")
      :ok = Sqlite3.execute(conn, "CREATE TABLE t (x INTEGER)")
      :ok = Sqlite3.execute(conn, "PRAGMA user_version = 220")
      :ok = Sqlite3.close(conn)

      assert {:ok, source} = Database.open(path, "secret")
      assert {:ok, 220} = Database.user_version(source)
      Database.close(source)

      assert {:error, :invalid_password_or_database} = Database.open(path, "wrong")
      assert {:error, :password_required} = Database.open(path, nil)
    end
  end
end
