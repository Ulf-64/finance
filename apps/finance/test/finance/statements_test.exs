defmodule Finance.StatementsTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures

  alias Finance.Accounts
  alias Finance.Repo
  alias Finance.Statement
  alias Finance.Statements
  alias Finance.Statements.Storage

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  defp upload(name \\ "auszug.pdf", data \\ @pdf) do
    %{filename: name, content_type: "application/pdf", data: data}
  end

  test "stores a PDF on disk and lists it without loading it", %{scope: scope} do
    assert {:ok, statement} =
             Statements.create(scope, %{statement_date: ~D[2026-01-31]}, upload())

    assert statement.name == "auszug"
    assert statement.bank == "Ohne Bank"
    assert statement.directory == "#{scope.user.id}/Ohne_Bank"
    assert statement.byte_size == byte_size(@pdf)
    assert String.length(statement.digest) == 64
    assert statement.imported
    assert File.exists?(path!(statement))

    [listed] = Statements.list(scope)
    assert listed.id == statement.id
    assert listed.statement_date == ~D[2026-01-31]
    assert {:ok, @pdf} = Statements.read(scope, statement.id)
  end

  test "assigns a user-owned account and rejects a foreign one", %{scope: scope} do
    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Giro",
        "iban" => "DE89370400440532013000"
      })

    assert {:ok, statement} =
             Statements.create(scope, %{account_id: account.id}, upload())

    assert statement.account_id == account.id

    other_scope = user_scope_fixture()

    assert {:ok, other} =
             Statements.create(other_scope, %{account_id: account.id}, upload("other.pdf"))

    assert other.account_id == nil
  end

  test "update rejects another user's account", %{scope: scope} do
    {:ok, foreign} = Accounts.create_account(user_scope_fixture(), %{"name" => "Fremd"})
    assert {:ok, statement} = Statements.create(scope, %{}, upload())

    assert {:error, changeset} =
             Statements.update(scope, statement.id, %{"account_id" => foreign.id})

    assert "ist kein eigenes Konto" in errors_on(changeset).account_id
    assert Statements.get!(scope, statement.id).account_id == nil
  end

  test "rejects duplicates by digest", %{scope: scope} do
    assert {:ok, _} = Statements.create(scope, %{}, upload())

    assert {:error, :duplicate} = Statements.create(scope, %{}, upload("copy.pdf"))
    assert length(Statements.list(scope)) == 1
  end

  test "rejects duplicates by bank identifier", %{scope: scope} do
    assert {:ok, _} =
             Statements.store_fetched(scope, account_fixture(scope), %{
               entries: [entry("2026-00001.pdf", "other content", ["fints:12030000:DE1:2026:1"])]
             })

    assert {:ok, %{new: 0, skipped: 1}} =
             Statements.store_fetched(scope, account_fixture(scope), %{
               entries: [
                 entry("2026-00002.pdf", "different content", ["fints:12030000:DE1:2026:1"])
               ]
             })

    assert length(Statements.list(scope)) == 1
  end

  test "adds unknown identifiers to a statement matched by digest", %{scope: scope} do
    account = account_fixture(scope)

    assert {:ok, %{new: 1}} =
             Statements.store_fetched(scope, account, %{
               entries: [entry("2026-00001.pdf", "same content", ["fints:old"])]
             })

    assert {:ok, %{new: 0, skipped: 1}} =
             Statements.store_fetched(scope, account, %{
               entries: [entry("2026-00001.pdf", "same content", ["fints:new"])]
             })

    assert [statement] = Statements.list(scope)
    assert statement.identifiers == ["fints:old", "fints:new"]
  end

  test "rejects non-PDF payloads", %{scope: scope} do
    assert {:error, :not_a_pdf} =
             Statements.create(scope, %{}, %{
               filename: "fake.pdf",
               content_type: "application/pdf",
               data: "not a pdf"
             })
  end

  test "updates metadata, moves it and deletes the file", %{scope: scope} do
    assert {:ok, statement} = Statements.create(scope, %{}, upload())
    path = path!(statement)

    assert {:ok, updated} =
             Statements.update(scope, statement.id, %{
               name: "Januar",
               statement_date: ~D[2026-01-31]
             })

    assert updated.name == "Januar"
    assert File.exists?(path)

    assert {:ok, _} = Statements.delete(scope, statement.id)
    refute File.exists?(path)
    assert Statements.list(scope) == []
  end

  test "marks statements as read", %{scope: scope} do
    assert {:ok, first} = Statements.create(scope, %{}, upload())
    assert {:ok, _second} = Statements.create(scope, %{}, upload("zwei.pdf", @pdf <> "2"))

    assert Statements.unvisited_count(scope) == 2

    assert {:ok, %{visited: true}} = Statements.mark_visited(scope, first.id)
    assert Statements.unvisited_count(scope) == 1

    assert Statements.mark_all_visited(scope) == 1
    assert Statements.unvisited_count(scope) == 0
    assert Statements.list(scope, unvisited: true) == []
  end

  test "moves a statement within the user order", %{scope: scope} do
    assert {:ok, first} = Statements.create(scope, %{}, upload("a.pdf", @pdf <> "a"))
    assert {:ok, second} = Statements.create(scope, %{}, upload("b.pdf", @pdf <> "b"))

    assert Enum.map(Statements.list(scope), & &1.id) == [first.id, second.id]

    assert {:ok, :moved} = Statements.move(scope, second.id, :up)
    assert Enum.map(Statements.list(scope), & &1.id) == [second.id, first.id]

    assert {:ok, :unchanged} = Statements.move(scope, second.id, :up)
  end

  test "isolates users", %{scope: scope} do
    assert {:ok, statement} = Statements.create(scope, %{}, upload())
    other_scope = user_scope_fixture()

    assert Statements.list(other_scope) == []
    assert Statements.get(other_scope, statement.id) == nil
    assert {:error, :not_found} = Statements.delete(other_scope, statement.id)
    assert Repo.get(Statement, statement.id)
  end

  defp account_fixture(scope) do
    {:ok, account} = Accounts.create_account(scope, %{"name" => "Giro", "bank" => "DKB"})
    account
  end

  defp entry(filename, content, identifiers) do
    path =
      Path.join(
        System.tmp_dir!(),
        "statements-test-#{System.unique_integer([:positive])}.pdf"
      )

    File.write!(path, @pdf <> content)

    %{
      path: path,
      filename: filename,
      statement_number: 1,
      statement_year: 2026,
      statement_date: ~D[2026-01-31],
      identifiers: identifiers
    }
  end

  defp path!(statement) do
    {:ok, path} = Storage.path(statement.directory, statement.filename)
    path
  end
end
