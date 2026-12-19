defmodule Finance.Database.BackupWorker do
  @moduledoc """
  Writes a nightly database snapshot and keeps the newest automatic backups.
  Afterwards the statement PDFs are mirrored into `<backup dir>/statements`
  (`Finance.Statements.Storage.mirror/1`).

  Manual backups are never pruned by this worker.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  alias Finance.Statements.Storage

  @impl Oban.Worker
  def perform(_job) do
    with {:ok, _path} <- Finance.Database.backup(:automatic),
         :ok <- Finance.Database.prune_backups(),
         {:ok, _copied} <- Storage.mirror(Path.join(Finance.Database.backup_dir(), "statements")) do
      :ok
    end
  end
end
