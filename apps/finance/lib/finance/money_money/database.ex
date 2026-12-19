defmodule Finance.MoneyMoney.Database do
  @moduledoc """
  Read-only access to a MoneyMoney SQLite database.

  MoneyMoney stores its data in SQLCipher-encrypted SQLite. This module opens
  an uploaded copy with `PRAGMA query_only = ON` and never writes to it. It is
  deliberately separate from `Finance.Repo`: the MoneyMoney schema has its own
  `PRAGMA user_version`, collations and FTS tables and must not run the app's
  Ecto migrations.

  The SQLCipher key is the MoneyMoney database password. MoneyMoney uses
  compatibility profile 4 by default and falls back to 3 and 1 for older
  databases (`SPECIFICATION.md` §5.2), so we try the same profiles.
  """

  alias Exqlite.Sqlite3

  @required_tables ~w(accounts account_groups balance_chart banks categories category_groups recipients securities transactions)

  @type conn :: Sqlite3.db()
  @type row :: map()

  @doc """
  Opens `path` read-only. `password` is the MoneyMoney database password, or
  `nil` for an unencrypted copy.
  """
  @spec open(Path.t(), String.t() | nil) :: {:ok, conn()} | {:error, term()}
  def open(path, password \\ nil) when is_binary(path) do
    cond do
      not File.exists?(path) ->
        {:error, :not_found}

      password in [nil, ""] ->
        open_plain(path)

      not Finance.Database.cipher_available?() ->
        {:error, :cipher_unavailable}

      true ->
        open_encrypted(path, password)
    end
  end

  @doc "Closes a connection opened with `open/2`."
  @spec close(conn()) :: :ok
  def close(conn), do: Sqlite3.close(conn)

  @doc "Returns the schema version stored in `PRAGMA user_version`."
  @spec user_version(conn()) :: {:ok, non_neg_integer()} | {:error, term()}
  def user_version(conn) do
    with {:ok, [[version]]} <- query_rows(conn, "PRAGMA user_version") do
      {:ok, version || 0}
    end
  end

  @doc """
  Checks that the expected MoneyMoney tables exist.
  """
  @spec validate_schema(conn()) :: :ok | {:error, {:missing_tables, [String.t()]}}
  def validate_schema(conn) do
    with {:ok, rows} <- query_rows(conn, "SELECT name FROM sqlite_master WHERE type = 'table'") do
      existing = MapSet.new(rows, fn [name] -> name end)
      missing = Enum.reject(@required_tables, &MapSet.member?(existing, &1))

      if missing == [], do: :ok, else: {:error, {:missing_tables, missing}}
    end
  end

  @doc """
  Runs a query and returns rows as maps keyed by column name.
  """
  @spec query(conn(), String.t(), list()) :: {:ok, [row()]} | {:error, term()}
  def query(conn, sql, params \\ []) do
    case Sqlite3.prepare(conn, sql) do
      {:ok, stmt} ->
        try do
          with :ok <- Sqlite3.bind(stmt, params),
               {:ok, columns} <- Sqlite3.columns(conn, stmt),
               {:ok, rows} <- Sqlite3.fetch_all(conn, stmt) do
            {:ok, Enum.map(rows, &Map.new(Enum.zip(columns, &1)))}
          end
        after
          Sqlite3.release(conn, stmt)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Runs a query and returns the raw row lists.
  """
  @spec query_rows(conn(), String.t(), list()) :: {:ok, [[term()]]} | {:error, term()}
  def query_rows(conn, sql, params \\ []) do
    case Sqlite3.prepare(conn, sql) do
      {:ok, stmt} ->
        try do
          with :ok <- Sqlite3.bind(stmt, params),
               {:ok, rows} <- Sqlite3.fetch_all(conn, stmt) do
            {:ok, rows}
          end
        after
          Sqlite3.release(conn, stmt)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  ## Opening

  defp open_plain(path) do
    case Sqlite3.open(path, mode: :readonly) do
      {:ok, conn} ->
        result =
          with :ok <- verify(conn),
               :ok <- Sqlite3.execute(conn, "PRAGMA query_only = ON") do
            :ok
          end

        case result do
          :ok ->
            {:ok, conn}

          {:error, reason} ->
            Sqlite3.close(conn)

            if encrypted_error?(reason) do
              {:error, :password_required}
            else
              {:error, reason}
            end
        end

      error ->
        error
    end
  end

  defp open_encrypted(path, password) do
    Enum.reduce_while([4, 3, 1, nil], {:error, :invalid_password_or_database}, fn compat, _acc ->
      case try_open(path, password, compat) do
        {:ok, conn} -> {:halt, {:ok, conn}}
        {:error, _reason} -> {:cont, {:error, :invalid_password_or_database}}
      end
    end)
  end

  defp try_open(path, password, compat) do
    with {:ok, conn} <- Sqlite3.open(path, mode: :readonly) do
      result =
        with :ok <- set_compatibility(conn, compat),
             :ok <- set_key(conn, password),
             :ok <- verify(conn),
             :ok <- Sqlite3.execute(conn, "PRAGMA query_only = ON") do
          :ok
        end

      case result do
        :ok ->
          {:ok, conn}

        {:error, reason} ->
          Sqlite3.close(conn)
          {:error, reason}
      end
    end
  end

  defp set_compatibility(_conn, nil), do: :ok

  defp set_compatibility(conn, compat),
    do: Sqlite3.execute(conn, "PRAGMA cipher_compatibility = #{compat}")

  defp set_key(conn, password) do
    Sqlite3.execute(conn, "PRAGMA key = #{Finance.Database.key_pragma_value(password)}")
  end

  defp verify(conn) do
    case query_rows(conn, "SELECT count(*) FROM sqlite_master") do
      {:ok, [[_count]]} -> :ok
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp encrypted_error?(reason) do
    message = inspect(reason)
    String.contains?(message, "not a database") or String.contains?(message, "file is encrypted")
  end
end
