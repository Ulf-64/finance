defmodule Finance.Release do
  @moduledoc """
  Release tasks for running Ecto migrations from a built release, where
  `mix` is not available.

  Invoke via the release binary's `eval` command:

      bin/finance_web eval "Finance.Release.migrate()"
      bin/finance_web eval "Finance.Release.rollback(Finance.Repo, 20260101000000)"

  The eval command starts the runtime config (so `DATABASE_PATH` must be set)
  but does not boot the supervision tree — migrations run against a one-off
  repo connection that's torn down when the eval finishes.

  Schema upgrades run against a temporary copy of the database. The live file
  is replaced only after the migrations and a full integrity check succeeded;
  the previous file is kept next to it as `*.pre-upgrade-<timestamp>`.
  """

  require Logger

  @app :finance_web
  @finance_app :finance

  def migrate do
    load_app()

    for repo <- repos() do
      migrate_repo(repo)
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp migrate_repo(repo) do
    config = repo.config()
    database = config[:database]
    key = database_key(config)

    cond do
      not File.exists?(database) ->
        run_migrations(repo, database)

      pending_migrations?(repo) ->
        upgrade_database(repo, database, key)

      true ->
        :ok
    end
  end

  # Only upgrade on demand. The release entrypoint runs migrate on every
  # start, so copying the database unconditionally would duplicate the file on
  # each boot.
  #
  # A database that cannot be read through the repo (for example a plaintext
  # file while DATABASE_KEY_FILE is set) is treated as pending: the upgrade
  # path below converts it before running migrations.
  defp pending_migrations?(repo) do
    {:ok, migrations, _apps} =
      Ecto.Migrator.with_repo(repo, &Ecto.Migrator.migrations/1)

    # `:down` marks a migration that is present on disk but not yet applied.
    Enum.any?(migrations, fn {direction, _version, _name} -> direction == :down end)
  rescue
    _error -> true
  end

  defp upgrade_database(repo, database, key) do
    temp = "#{database}.upgrade-#{System.unique_integer([:positive])}"

    try do
      with :ok <- Finance.Database.copy_database(database, temp, key),
           :ok <- run_migrations(repo, temp),
           :ok <- Finance.Database.integrity_check_file(temp, key, :full),
           :ok <- swap_database(database, temp) do
        :ok
      else
        {:error, reason} ->
          raise "Database upgrade failed: #{inspect(reason)}"
      end
    after
      remove_database_files(temp)
    end
  end

  defp database_key(config) do
    case config[:key_file] do
      nil ->
        nil

      path ->
        unless Finance.Database.cipher_available?() do
          raise """
          DATABASE_KEY_FILE is set, but this exqlite build was compiled without
          SQLCipher. Rebuild exqlite against SQLCipher before enabling database
          encryption (see docs/database.md).
          """
        end

        Finance.Database.read_or_create_key!(path)
    end
  end

  defp run_migrations(repo, database) do
    original = Application.get_env(@finance_app, repo)
    Application.put_env(@finance_app, repo, Keyword.put(original, :database, database))

    try do
      # One connection: with the default two, both switch a new file to WAL
      # at once and one of them logs "database is locked" on the first start.
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true), pool_size: 1)

      :ok
    rescue
      error ->
        Logger.error("Database migration failed: #{Exception.message(error)}")
        {:error, Exception.message(error)}
    after
      Application.put_env(@finance_app, repo, original)
    end
  end

  defp swap_database(database, temp) do
    timestamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d-%H%M%S")
    backup = "#{database}.pre-upgrade-#{timestamp}"
    wal = database <> "-wal"
    shm = database <> "-shm"
    parked_wal = "#{database}.pre-upgrade-wal"
    parked_shm = "#{database}.pre-upgrade-shm"

    File.cp!(database, backup)
    copy_if_exists(wal, backup <> "-wal")
    copy_if_exists(shm, backup <> "-shm")

    # The old WAL belongs to the old file and must not be replayed against
    # the upgraded database. Park it instead of deleting so a failed rename
    # can still restore the original file set.
    try do
      move_if_exists(wal, parked_wal)
      move_if_exists(shm, parked_shm)
      File.rename!(temp, database)
    rescue
      error ->
        move_if_exists(parked_wal, wal)
        move_if_exists(parked_shm, shm)
        reraise error, __STACKTRACE__
    end

    File.rm(parked_wal)
    File.rm(parked_shm)
    move_if_exists(temp <> "-wal", wal)
    move_if_exists(temp <> "-shm", shm)

    Logger.info("Database upgraded; previous copy kept at #{backup}")
    :ok
  rescue
    error ->
      {:error, Exception.message(error)}
  end

  defp copy_if_exists(source, target) do
    if File.exists?(source), do: File.cp!(source, target)
  end

  defp move_if_exists(source, target) do
    if File.exists?(source), do: File.rename!(source, target)
  end

  defp remove_database_files(path) do
    Enum.each([path, path <> "-wal", path <> "-shm"], &File.rm/1)
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
    Application.load(@finance_app)
  end
end
