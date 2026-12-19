defmodule Finance.Database.BackupWorkerTest do
  use Finance.DataCase, async: false

  alias Finance.Database
  alias Finance.Database.BackupWorker

  setup do
    dir = Database.backup_dir()
    File.rm_rf!(dir)
    original = Application.get_env(:finance, :database_backup)
    on_exit(fn -> Application.put_env(:finance, :database_backup, original) end)
    :ok
  end

  test "creates an automatic backup and keeps the configured number" do
    Application.put_env(:finance, :database_backup,
      path: Database.backup_dir(),
      keep: 1
    )

    assert :ok = BackupWorker.perform(%Oban.Job{})
    assert [%{kind: :automatic}] = Database.list_backups()

    assert {:ok, _manual} = Database.backup(:manual)
    assert :ok = BackupWorker.perform(%Oban.Job{})

    backups = Database.list_backups()
    assert length(Enum.filter(backups, &(&1.kind == :automatic))) == 1
    assert Enum.any?(backups, &(&1.kind == :manual))
  end

  test "mirrors the statement PDFs into the backup directory" do
    user_id = System.unique_integer([:positive])

    assert {:ok, location} =
             Finance.Statements.Storage.write(user_id, "DKB", "auszug.pdf", "%PDF-1.4")

    assert :ok = BackupWorker.perform(%Oban.Job{})

    copy = Path.join([Database.backup_dir(), "statements", location.directory, location.filename])
    assert File.read!(copy) == "%PDF-1.4"
  end
end
