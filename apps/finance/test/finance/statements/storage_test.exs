defmodule Finance.Statements.StorageTest do
  use ExUnit.Case, async: false

  alias Finance.Statement
  alias Finance.Statements.Storage

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  test "writes and reads a statement below the per-bank directory" do
    user_id = System.unique_integer([:positive])

    assert {:ok, location} = Storage.write(user_id, "DKB", "2026-01-31-auszug.pdf", @pdf)
    assert location.directory == "#{user_id}/DKB"
    assert location.filename == "2026-01-31-auszug.pdf"

    statement = %Statement{
      directory: location.directory,
      filename: location.filename
    }

    assert {:ok, @pdf} = Storage.read(statement)
    assert :ok = Storage.delete(statement)
    assert {:error, :enoent} = Storage.read(statement)
  end

  test "sanitises bank names and file names" do
    assert Storage.path_segment("DKB") == "DKB"
    assert Storage.path_segment("Sparkasse Köln/Bonn") == "Sparkasse_K_ln_Bonn"
    assert Storage.path_segment(nil) == "unbekannt"
    assert Storage.path_segment("...") == "unbekannt"

    user_id = System.unique_integer([:positive])
    assert {:ok, location} = Storage.write(user_id, "../etc", "../../passwd.pdf", @pdf)
    assert location.filename == "passwd.pdf"
    assert String.starts_with?(location.directory, "#{user_id}/")
    refute location.directory =~ ".."
  end

  test "refuses paths outside the archive" do
    statement = %Statement{directory: "../..", filename: "passwd"}

    assert {:error, :outside_statements_dir} = Storage.read(statement)
    assert {:error, :outside_statements_dir} = Storage.path("../..", "passwd")
  end

  test "mirrors the archive, skips unchanged files and keeps deleted ones" do
    user_id = System.unique_integer([:positive])
    target = Path.join(System.tmp_dir!(), "finance-mirror-#{user_id}")
    on_exit(fn -> File.rm_rf!(target) end)

    assert {:ok, location} = Storage.write(user_id, "DKB", "2026-01-31-auszug.pdf", @pdf)
    statement = %Statement{directory: location.directory, filename: location.filename}
    copy = Path.join([target, location.directory, location.filename])

    assert {:ok, copied} = Storage.mirror(target)
    assert copied >= 1
    assert File.read!(copy) == @pdf

    # Unchanged files are not copied again.
    assert {:ok, 0} = Storage.mirror(target)

    # A statement deleted from the archive stays in the mirror.
    assert :ok = Storage.delete(statement)
    assert {:ok, 0} = Storage.mirror(target)
    assert File.read!(copy) == @pdf
  end
end
