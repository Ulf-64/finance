defmodule Finance.DatabaseBackupsTest do
  # Changes the application-wide backup directory, so not async.
  use ExUnit.Case, async: false

  alias Finance.Database

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "finance-backups-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    previous = Application.get_env(:finance, :database_backup)
    Application.put_env(:finance, :database_backup, Keyword.put(previous || [], :path, dir))

    on_exit(fn ->
      Application.put_env(:finance, :database_backup, previous)
      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
  end

  # Writes an automatic backup file whose modification time is `datetime`.
  defp auto_backup(dir, datetime) do
    name = "finance-backup-auto-#{Calendar.strftime(datetime, "%Y%m%d-%H%M%S")}.db"
    path = Path.join(dir, name)
    File.write!(path, "")
    File.touch!(path, DateTime.to_unix(datetime))
    name
  end

  test "lists backups newest first across a month boundary", %{dir: dir} do
    nov_29 = auto_backup(dir, ~U[2026-11-29 03:00:00Z])
    dec_01 = auto_backup(dir, ~U[2026-12-01 03:00:00Z])
    nov_30 = auto_backup(dir, ~U[2026-11-30 03:00:00Z])

    assert Enum.map(Database.list_backups(), & &1.name) == [dec_01, nov_30, nov_29]
  end

  test "pruning keeps the newest automatic backups", %{dir: dir} do
    nov_29 = auto_backup(dir, ~U[2026-11-29 03:00:00Z])
    nov_30 = auto_backup(dir, ~U[2026-11-30 03:00:00Z])
    dec_01 = auto_backup(dir, ~U[2026-12-01 03:00:00Z])

    :ok = Database.prune_backups(2)

    assert File.exists?(Path.join(dir, dec_01))
    assert File.exists?(Path.join(dir, nov_30))
    refute File.exists?(Path.join(dir, nov_29))
  end
end
