defmodule Finance.Database do
  @moduledoc """
  Maintenance for the SQLite database file.

  Backups, integrity checks, repair and rekeying work on the database *file*
  rather than on the Ecto pool. A maintenance action therefore never depends
  on a checked-out application connection and can also run before the
  application boots (see `Finance.Release.migrate/0`).

  Encryption is opt-in. When `DATABASE_KEY_FILE` is configured, `Finance.Repo`
  opens the database with SQLCipher. The key file contains the passphrase
  base64-encoded; it is created with mode `0600` on first boot.
  """

  require Logger

  alias Finance.Repo

  @backup_prefix "finance-backup"
  @default_keep 7
  @min_password_length 8
  @max_password_length 1024

  ## Configuration

  def database_path, do: Repo.config()[:database]

  def key_file, do: Repo.config()[:key_file]

  def backup_dir do
    case backup_config()[:path] do
      nil -> Path.join(Path.dirname(database_path()), "backups")
      path -> Path.expand(path)
    end
  end

  def backup_keep do
    case backup_config()[:keep] do
      keep when is_integer(keep) and keep > 0 -> keep
      _ -> @default_keep
    end
  end

  defp backup_config do
    Application.get_env(:finance, :database_backup, [])
  end

  def schema_version do
    case Repo.query("SELECT MAX(version) FROM schema_migrations") do
      {:ok, %{rows: [[nil]]}} -> nil
      {:ok, %{rows: [[version]]}} -> version
      _ -> nil
    end
  end

  ## Encryption

  def encrypted? do
    case key_file() do
      nil -> false
      path -> File.exists?(path)
    end
  end

  @doc """
  Whether this exqlite build can encrypt (i.e. was linked against SQLCipher).
  """
  def cipher_available? do
    case Exqlite.Sqlite3.open(":memory:") do
      {:ok, conn} ->
        try do
          with :ok <- Exqlite.Sqlite3.execute(conn, "PRAGMA key = 'probe'"),
               {:ok, stmt} <- Exqlite.Sqlite3.prepare(conn, "PRAGMA cipher_version"),
               {:ok, rows} <- Exqlite.Sqlite3.fetch_all(conn, stmt) do
            case rows do
              [[version | _]] when is_binary(version) -> version != ""
              _ -> false
            end
          else
            _ -> false
          end
        after
          Exqlite.Sqlite3.close(conn)
        end

      _ ->
        false
    end
  end

  @doc false
  def key_pragma_value(key) when is_binary(key) do
    "'" <> String.replace(key, "'", "''") <> "'"
  end

  @doc false
  def read_key!(path \\ key_file()) do
    path || raise ArgumentError, "DATABASE_KEY_FILE is not configured"

    case File.read(path) do
      {:ok, contents} ->
        with {:ok, key} <- Base.decode64(String.trim(contents)),
             true <- byte_size(key) > 0,
             false <- String.contains?(key, <<0>>) do
          key
        else
          _ -> raise "Database key file #{path} is invalid"
        end

      {:error, reason} ->
        raise "Database key file #{path} cannot be read: #{:file.format_error(reason)}"
    end
  end

  @doc false
  def read_or_create_key!(path \\ key_file()) do
    path || raise ArgumentError, "DATABASE_KEY_FILE is not configured"

    if File.exists?(path) do
      read_key!(path)
    else
      key = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      write_key!(path, key)
      key
    end
  end

  @doc false
  def write_key!(path, key) do
    File.mkdir_p!(Path.dirname(path))
    tmp = "#{path}.tmp-#{System.unique_integer([:positive])}"

    try do
      File.write!(tmp, Base.encode64(key) <> "\n")
      File.chmod!(tmp, 0o600)
      File.rename!(tmp, path)
      :ok
    after
      File.rm(tmp)
    end
  end

  ## Backups

  def backup(kind \\ :manual) when kind in [:manual, :automatic] do
    dir = backup_dir()
    File.mkdir_p!(dir)
    target = unique_backup_path(dir, kind)
    key = if encrypted?(), do: read_key!(), else: nil

    with :ok <- copy_database(database_path(), target, key),
         :ok <- restrict_file(target) do
      {:ok, target}
    else
      {:error, reason} ->
        File.rm(target)
        {:error, format_error(reason)}
    end
  end

  def list_backups do
    dir = backup_dir()

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(&String.starts_with?(&1, "#{@backup_prefix}-"))
        |> Enum.filter(&String.ends_with?(&1, ".db"))
        |> Enum.flat_map(fn name -> backup_entry(Path.join(dir, name), name) end)
        # DateTimes compare structurally as terms (day before month), so the
        # sort key is the Unix time; prune_backups/1 relies on newest-first.
        |> Enum.sort_by(&{DateTime.to_unix(&1.updated_at), &1.name}, :desc)

      {:error, _reason} ->
        []
    end
  end

  def prune_backups(keep \\ backup_keep()) do
    list_backups()
    |> Enum.filter(&(&1.kind == :automatic))
    |> Enum.drop(keep)
    |> Enum.each(fn backup -> File.rm(backup.path) end)

    :ok
  end

  def backup_path(name) when is_binary(name) do
    if Path.basename(name) == name and String.ends_with?(name, ".db") do
      path = Path.join(backup_dir(), name)

      if File.regular?(path) do
        {:ok, path}
      else
        :error
      end
    else
      :error
    end
  end

  def backup_path(_), do: :error

  ## Integrity and repair

  def integrity_check(kind \\ :full) when kind in [:quick, :full] do
    key = if encrypted?(), do: read_key!(), else: nil
    integrity_check_file(database_path(), key, kind)
  end

  def integrity_check_file(path, key \\ nil, kind \\ :full) when kind in [:quick, :full] do
    pragma = if kind == :quick, do: "quick_check", else: "integrity_check"

    with_connection(
      path,
      key,
      fn conn ->
        case query_rows(conn, "PRAGMA #{pragma}") do
          {:ok, [["ok"]]} ->
            :ok

          {:ok, rows} ->
            issues =
              rows
              |> List.flatten()
              |> Enum.map(&to_string/1)
              |> Enum.take(20)
              |> Enum.join("\n")

            {:error, issues}

          {:error, reason} ->
            {:error, reason}
        end
      end,
      readonly: true
    )
    |> format_result()
  end

  def repair do
    key = if encrypted?(), do: read_key!(), else: nil
    repair_file(database_path(), key)
  end

  def repair_file(path, key \\ nil) do
    with_connection(path, key, fn conn ->
      with :ok <- execute(conn, "PRAGMA wal_checkpoint(TRUNCATE)"),
           :ok <- execute(conn, "REINDEX"),
           :ok <- execute(conn, "VACUUM") do
        :ok
      end
    end)
    |> format_result()
  end

  ## Key rotation

  def change_password(current, new, confirmation) do
    cond do
      not encrypted?() ->
        {:error,
         "Die Datenbank ist nicht verschlüsselt. Setze DATABASE_KEY_FILE und starte die Anwendung neu."}

      not cipher_available?() ->
        {:error, "SQLCipher ist in diesem Build nicht verfügbar."}

      not is_binary(new) or byte_size(new) < @min_password_length ->
        {:error, "Das neue Passwort muss mindestens #{@min_password_length} Zeichen lang sein."}

      byte_size(new) > @max_password_length ->
        {:error, "Das neue Passwort ist zu lang."}

      String.contains?(new, <<0>>) ->
        {:error, "Das neue Passwort enthält ein ungültiges Zeichen."}

      new != confirmation ->
        {:error, "Die Passwörter stimmen nicht überein."}

      true ->
        rotate_key(current || "", new)
    end
  end

  defp rotate_key(current, new_key) do
    path = key_file()
    db = database_path()
    old_key = read_key!(path)
    # The key file stores the passphrase base64-encoded, so accept both the
    # decoded passphrase and the file's literal contents.
    stored = path |> File.read!() |> String.trim()

    cond do
      not (Plug.Crypto.secure_compare(current, old_key) or
               Plug.Crypto.secure_compare(current, stored)) ->
        {:error, "Das aktuelle Passwort ist falsch."}

      not readable?(db, old_key) ->
        {:error, "Die Datenbank konnte mit dem gespeicherten Schlüssel nicht gelesen werden."}

      true ->
        do_rotate_key(db, path, old_key, new_key)
    end
  end

  defp do_rotate_key(db, path, old_key, new_key) do
    pending_key = "#{path}.new-#{System.unique_integer([:positive])}"

    # Stop the pool first so no connection can write while the file is
    # checkpointed and rekeyed.
    with :ok <- stop_repo(),
         :ok <- checkpoint_database(db, old_key),
         :ok <- write_key!(pending_key, new_key) do
      case rekey(db, old_key, new_key) do
        :ok ->
          case replace_key_file(pending_key, path) do
            :ok ->
              case ensure_repo_running() do
                :ok ->
                  :ok

                {:error, reason} ->
                  rollback_key_change(db, path, old_key, new_key, pending_key, reason)
              end

            {:error, reason} ->
              rollback_key_change(db, path, old_key, new_key, pending_key, reason)
          end

        {:error, reason} ->
          File.rm(pending_key)
          _ = ensure_repo_running()
          {:error, "Passwort konnte nicht geändert werden: #{format_error(reason)}"}
      end
    else
      {:error, reason} ->
        File.rm(pending_key)
        _ = ensure_repo_running()
        {:error, format_error(reason)}
    end
  end

  @doc false
  def rekey(path, old_key, new_key) do
    result =
      with_connection(path, old_key, fn conn ->
        execute(conn, "PRAGMA rekey = #{key_pragma_value(new_key)}")
      end)

    case format_result(result) do
      :ok ->
        if readable?(path, new_key) do
          :ok
        else
          {:error, :rekey_unreadable}
        end

      error ->
        error
    end
  end

  defp rollback_key_change(db, path, old_key, new_key, pending_key, reason) do
    _ = File.rm(pending_key)
    _ = stop_repo()

    cond do
      readable?(db, old_key) ->
        # The rekey never reached the file, so the old key file is still valid.
        :ok

      readable?(db, new_key) ->
        case rekey(db, new_key, old_key) do
          :ok ->
            :ok

          {:error, rollback_reason} ->
            Logger.error(
              "Database key rollback failed: #{format_error(rollback_reason)}. " <>
                "The database is encrypted with the new key; keep DATABASE_KEY_FILE as it is."
            )
        end

      true ->
        :ok
    end

    if readable?(db, old_key) do
      _ = write_key!(path, old_key)
    end

    _ = ensure_repo_running()

    {:error, "Passwort konnte nicht geändert werden: #{format_error(reason)}"}
  end

  ## File-level copies

  @doc false
  def copy_database(source, target, nil) do
    with :ok <- vacuum_into(source, target) do
      verify_plain_copy(target)
    end
    |> format_result()
  end

  def copy_database(source, target, key) when is_binary(key) do
    cond do
      readable?(source, key) ->
        export_encrypted(source, target, key, key)

      readable?(source, nil) ->
        export_encrypted(source, target, nil, key)

      true ->
        {:error, :unreadable_source}
    end
    |> case do
      :ok -> verify_encrypted_copy(target, key) |> format_result()
      error -> format_result(error)
    end
  end

  @doc false
  def readable?(path, nil) do
    result =
      with_connection(
        path,
        nil,
        fn conn ->
          case query_rows(conn, "SELECT count(*) FROM sqlite_master") do
            {:ok, [[_]]} -> :ok
            _ -> {:error, :unreadable}
          end
        end,
        readonly: true
      )

    result == :ok
  end

  def readable?(path, key) when is_binary(key) do
    result =
      with_connection(
        path,
        key,
        fn conn ->
          case query_rows(conn, "SELECT count(*) FROM sqlite_master") do
            {:ok, [[_]]} -> :ok
            _ -> {:error, :unreadable}
          end
        end,
        readonly: true
      )

    result == :ok
  end

  defp vacuum_into(source, target) do
    with_connection(source, nil, fn conn ->
      execute(conn, "VACUUM INTO #{quote_sql_string(target)}")
    end)
  end

  defp export_encrypted(source, target, source_key, target_key) do
    with_connection(source, source_key, fn conn ->
      with :ok <-
             execute(
               conn,
               "ATTACH DATABASE #{quote_sql_string(target)} AS backup " <>
                 "KEY #{key_pragma_value(target_key)}"
             ),
           :ok <- execute(conn, "SELECT sqlcipher_export('backup')"),
           :ok <- execute(conn, "DETACH DATABASE backup") do
        :ok
      end
    end)
  end

  defp verify_plain_copy(target) do
    if readable?(target, nil) do
      integrity_check_file(target, nil, :quick)
    else
      {:error, :unreadable_backup}
    end
  end

  defp verify_encrypted_copy(target, key) do
    cond do
      not readable?(target, key) -> {:error, :unreadable_backup}
      readable?(target, nil) -> {:error, :backup_not_encrypted}
      true -> integrity_check_file(target, key, :quick)
    end
  end

  ## Repo lifecycle

  defp checkpoint_database(db, key) do
    with_connection(db, key, fn conn -> execute(conn, "PRAGMA wal_checkpoint(TRUNCATE)") end)
    |> format_result()
  end

  defp stop_repo do
    case Supervisor.terminate_child(Finance.Supervisor, Finance.Repo) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, reason} -> {:error, "Repo konnte nicht gestoppt werden: #{inspect(reason)}"}
    end
  end

  defp ensure_repo_running do
    if Process.whereis(Finance.Repo) do
      verify_repo()
    else
      case Supervisor.restart_child(Finance.Supervisor, Finance.Repo) do
        {:ok, _pid} -> verify_repo()
        {:error, reason} -> {:error, "Repo konnte nicht gestartet werden: #{inspect(reason)}"}
      end
    end
  end

  # A restarted pool reports a successful start even when the key does not
  # match, so read through the repo once to prove the database is usable.
  defp verify_repo do
    case Repo.query("SELECT count(*) FROM sqlite_master") do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, "Datenbank ist nicht lesbar: #{inspect(reason)}"}
    end
  rescue
    error -> {:error, "Datenbank ist nicht lesbar: #{Exception.message(error)}"}
  catch
    kind, reason -> {:error, "Datenbank ist nicht lesbar: #{inspect({kind, reason})}"}
  end

  defp replace_key_file(pending, path) do
    File.rename!(pending, path)
    :ok
  rescue
    error -> {:error, Exception.message(error)}
  end

  ## Helpers

  defp unique_backup_path(dir, kind) do
    suffix = if kind == :automatic, do: "auto", else: "manual"
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d-%H%M%S%f")
    base = Path.join(dir, "#{@backup_prefix}-#{suffix}-#{stamp}")

    Stream.iterate(0, &(&1 + 1))
    |> Stream.map(fn
      0 -> base <> ".db"
      n -> "#{base}-#{n}.db"
    end)
    |> Enum.find(fn path -> not File.exists?(path) end)
  end

  defp backup_entry(path, name) do
    case File.stat(path, time: :posix) do
      {:ok, stat} ->
        [
          %{
            name: name,
            path: path,
            size: stat.size,
            updated_at: DateTime.from_unix!(stat.mtime),
            kind: backup_kind(name)
          }
        ]

      _ ->
        []
    end
  end

  defp backup_kind(name) do
    if String.starts_with?(name, "#{@backup_prefix}-auto-"), do: :automatic, else: :manual
  end

  defp restrict_file(path) do
    case File.chmod(path, 0o600) do
      :ok -> :ok
      {:error, reason} -> {:error, :file.format_error(reason)}
    end
  end

  defp with_connection(path, key, fun, opts \\ []) do
    mode = if opts[:readonly], do: [:readonly], else: [:readwrite, :create]

    case Exqlite.Sqlite3.open(path, mode: mode) do
      {:ok, conn} ->
        try do
          :ok = Exqlite.Sqlite3.set_busy_timeout(conn, 5_000)

          with :ok <- maybe_set_key(conn, key) do
            fun.(conn)
          end
        after
          Exqlite.Sqlite3.close(conn)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_set_key(_conn, nil), do: :ok
  defp maybe_set_key(conn, key), do: execute(conn, "PRAGMA key = #{key_pragma_value(key)}")

  defp execute(conn, sql) do
    case Exqlite.Sqlite3.execute(conn, sql) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp query_rows(conn, sql) do
    case Exqlite.Sqlite3.prepare(conn, sql) do
      {:ok, statement} ->
        try do
          Exqlite.Sqlite3.fetch_all(conn, statement)
        after
          Exqlite.Sqlite3.release(conn, statement)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp quote_sql_string(value), do: "'" <> String.replace(value, "'", "''") <> "'"

  defp format_result(:ok), do: :ok

  defp format_result({:error, reason}) when is_binary(reason), do: {:error, reason}

  defp format_result({:error, :unreadable_source}),
    do: {:error, "Die Quelldatenbank konnte nicht gelesen werden."}

  defp format_result({:error, :unreadable_backup}),
    do: {:error, "Die Sicherung konnte nicht gelesen werden."}

  defp format_result({:error, :backup_not_encrypted}),
    do: {:error, "Die Sicherung ist unverschlüsselt."}

  defp format_result({:error, :rekey_unreadable}),
    do: {:error, "Die Datenbank ist nach dem Rekey nicht lesbar."}

  defp format_result({:error, reason}), do: {:error, inspect(reason)}

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: format_result({:error, reason}) |> elem(1)
end
