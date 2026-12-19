defmodule Finance.Statements.Storage do
  @moduledoc """
  Filesystem archive for statement PDFs (SPECIFICATION.md §5.8):
  one directory per user and bank below the configured statements root.

  The database only stores the relative `directory` and the `filename`.
  Writes are atomic (temporary file + rename); reads and deletes always
  resolve a path inside the root, so a forged filename cannot escape it.

  `Finance.Database.BackupWorker` mirrors the archive nightly into
  `<backup dir>/statements` (see `mirror/1`). Configure `STATEMENTS_DIR` on a
  mounted volume so the archive survives a container rebuild.
  """

  alias Finance.Statement

  @default_dir "~/.finance/statements"

  @doc "Absolute root directory for all statement PDFs."
  @spec base_dir() :: String.t()
  def base_dir do
    configured =
      Application.get_env(:finance, :statements, [])[:dir] ||
        System.get_env("STATEMENTS_DIR") ||
        @default_dir

    Path.expand(configured)
  end

  @doc "Relative directory of one bank below the user's folder."
  @spec directory_for(user_id :: integer(), bank :: String.t() | nil) :: String.t()
  def directory_for(user_id, bank) do
    Path.join(to_string(user_id), path_segment(bank || "Ohne Bank"))
  end

  @doc """
  Writes `data` as `filename` into the bank directory. Returns the relative
  directory and the stored filename.
  """
  @spec write(integer(), String.t() | nil, String.t(), binary()) ::
          {:ok, %{directory: String.t(), filename: String.t()}} | {:error, term()}
  def write(user_id, bank, filename, data) when is_binary(data) do
    directory = directory_for(user_id, bank)
    filename = Path.basename(filename)

    with {:ok, root} <- ensure_root(),
         {:ok, dir} <- safe_join(root, directory),
         :ok <- mkdir_p(dir),
         {:ok, path} <- safe_join(root, Path.join(directory, filename)),
         :ok <- atomic_write(path, data) do
      {:ok, %{directory: directory, filename: filename}}
    end
  end

  @doc "Reads the PDF of a stored statement."
  @spec read(Statement.t()) :: {:ok, binary()} | {:error, term()}
  def read(%Statement{directory: directory, filename: filename}) do
    case path(directory, filename) do
      {:ok, path} -> File.read(path)
      error -> error
    end
  end

  @doc "Deletes the file of a statement. A missing file is not an error."
  @spec delete(Statement.t()) :: :ok | {:error, term()}
  def delete(%Statement{directory: directory, filename: filename}) do
    with {:ok, path} <- path(directory, filename) do
      case File.rm(path) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        {:error, reason} -> {:error, {:statements_dir, reason}}
      end
    end
  end

  @doc "Absolute path of a statement's PDF, guaranteed to be below the root."
  @spec path(String.t() | nil, String.t() | nil) :: {:ok, String.t()} | {:error, term()}
  def path(directory, filename) when is_binary(directory) and is_binary(filename) do
    with {:ok, root} <- ensure_root(),
         {:ok, path} <- safe_join(root, Path.join(directory, filename)) do
      {:ok, path}
    end
  end

  def path(_directory, _filename), do: {:error, :not_stored}

  @doc """
  Copies every PDF of the archive into `target`, keeping the relative layout.

  Files already in `target` with the same size are skipped, because stored
  statements never change. Files deleted from the archive stay in `target`,
  so the mirror also protects against an accidental delete. Returns the
  number of copied files.
  """
  @spec mirror(String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def mirror(target) when is_binary(target) do
    root = base_dir()

    root
    |> Path.join("**")
    |> Path.wildcard(match_dot: false)
    |> Enum.filter(&File.regular?/1)
    |> Enum.reject(&String.contains?(Path.basename(&1), ".tmp-"))
    |> Enum.reduce_while({:ok, 0}, fn source, {:ok, count} ->
      destination = Path.join(target, Path.relative_to(source, root))

      if size(source) == size(destination) do
        {:cont, {:ok, count}}
      else
        with :ok <- File.mkdir_p(Path.dirname(destination)),
             :ok <- File.cp(source, destination) do
          {:cont, {:ok, count + 1}}
        else
          {:error, reason} -> {:halt, {:error, {:statements_backup, reason}}}
        end
      end
    end)
  end

  defp size(path) do
    case File.stat(path) do
      {:ok, %File.Stat{size: size}} -> size
      {:error, _reason} -> nil
    end
  end

  @doc "Creates a unique temporary directory for a retrieval run."
  @spec temp_dir() :: {:ok, String.t()} | {:error, term()}
  def temp_dir do
    path =
      Path.join(
        System.tmp_dir!(),
        "finance-statements-#{System.unique_integer([:positive])}"
      )

    case File.mkdir_p(path) do
      :ok -> {:ok, path}
      {:error, reason} -> {:error, {:statements_dir, reason}}
    end
  end

  @doc "A filesystem-safe path segment for bank names and filenames."
  @spec path_segment(String.t() | nil) :: String.t()
  def path_segment(nil), do: "unbekannt"

  def path_segment(value) when is_binary(value) do
    value
    |> String.replace(~r/[^A-Za-z0-9._-]+/, "_")
    |> String.trim("_")
    |> String.trim(".")
    |> case do
      "" -> "unbekannt"
      segment -> String.slice(segment, 0, 80)
    end
  end

  defp ensure_root do
    root = base_dir()

    case File.mkdir_p(root) do
      :ok -> {:ok, root}
      {:error, reason} -> {:error, {:statements_dir, reason}}
    end
  end

  defp mkdir_p(dir) do
    case File.mkdir_p(dir) do
      :ok -> :ok
      {:error, reason} -> {:error, {:statements_dir, reason}}
    end
  end

  # `Path.expand` resolves ".." before the prefix check, so a directory or
  # filename from the database can never point outside the archive.
  defp safe_join(root, relative) do
    path = Path.expand(Path.join(root, relative))

    if path == root or String.starts_with?(path, root <> "/") do
      {:ok, path}
    else
      {:error, :outside_statements_dir}
    end
  end

  defp atomic_write(path, data) do
    temp = path <> ".tmp-#{System.unique_integer([:positive])}"

    with :ok <- File.write(temp, data),
         :ok <- File.rename(temp, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(temp)
        {:error, {:statements_dir, reason}}
    end
  end
end
