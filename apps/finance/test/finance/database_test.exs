defmodule Finance.DatabaseTest do
  use ExUnit.Case, async: true

  alias Finance.Database

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "finance-database-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    {:ok, dir: dir}
  end

  test "copies an unencrypted database", %{dir: dir} do
    source = create_database(Path.join(dir, "source.db"))
    target = Path.join(dir, "backup.db")

    assert :ok = Database.copy_database(source, target, nil)
    assert Database.readable?(target, nil)
    assert :ok = Database.integrity_check_file(target, nil, :quick)
  end

  test "repairs a database", %{dir: dir} do
    source = create_database(Path.join(dir, "source.db"))

    assert :ok = Database.repair_file(source)
    assert :ok = Database.integrity_check_file(source, nil, :full)
  end

  test "rejects a password change without encryption" do
    assert {:error, message} =
             Database.change_password("old", "new-password", "new-password")

    assert message =~ "nicht verschlüsselt"
  end

  test "encrypts a copy and rotates the key", %{dir: dir} do
    if Database.cipher_available?() do
      source = create_database(Path.join(dir, "source.db"))
      encrypted = Path.join(dir, "encrypted.db")
      key = "initial passphrase"
      new_key = "rotated passphrase"

      assert :ok = Database.copy_database(source, encrypted, key)
      assert Database.readable?(encrypted, key)
      refute Database.readable?(encrypted, nil)
      assert :ok = Database.integrity_check_file(encrypted, key, :full)

      assert :ok = Database.rekey(encrypted, key, new_key)
      assert Database.readable?(encrypted, new_key)
      refute Database.readable?(encrypted, key)
    end
  end

  defp create_database(path, key \\ nil) do
    {:ok, conn} = Exqlite.Sqlite3.open(path)

    if key do
      :ok = Exqlite.Sqlite3.execute(conn, "PRAGMA key = #{Database.key_pragma_value(key)}")
    end

    :ok =
      Exqlite.Sqlite3.execute(
        conn,
        "CREATE TABLE entries (id INTEGER PRIMARY KEY AUTOINCREMENT, value TEXT)"
      )

    :ok = Exqlite.Sqlite3.execute(conn, "INSERT INTO entries (value) VALUES ('a'), ('b')")
    :ok = Exqlite.Sqlite3.close(conn)

    path
  end
end
