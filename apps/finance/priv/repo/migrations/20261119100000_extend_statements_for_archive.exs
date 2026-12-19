defmodule Finance.Repo.Migrations.ExtendStatementsForArchive do
  use Ecto.Migration

  @moduledoc """
  Turns the upload-only statement table into MoneyMoney's statement archive
  (SPECIFICATION.md §5.8, §6.6, §8.6):

    * the PDF moves from the `data` column to a per-bank directory; the row
      keeps the relative `directory` and the `filename`
    * bank metadata: `statement_number`, `statement_year`, `order_id`,
      `user_order`, `statement_date`, `fetched_at`, `imported`
    * archive states: `visited` (local read mark), `receipt_required`,
      `receipt_code`, `receipt_sent_at`
    * `identifiers` for bank-specific duplicate detection next to the digest
    * `source` records how the statement arrived (`import`, `fints`, ...)

  Existing rows are exported before the `data` column is dropped. If the
  export cannot write to the configured directory the migration fails loudly
  instead of silently losing the PDFs.
  """

  def up do
    alter table(:statements) do
      add :bank, :string
      add :directory, :string
      add :statement_number, :integer
      add :statement_year, :integer
      add :order_id, :integer
      add :user_order, :integer, null: false, default: 0
      add :fetched_at, :utc_datetime
      add :imported, :boolean, null: false, default: false
      add :visited, :boolean, null: false, default: false
      add :receipt_required, :boolean, null: false, default: false
      add :receipt_code, :string
      add :receipt_sent_at, :utc_datetime
      add :identifiers, {:array, :string}, null: false, default: []
      add :source, :string
    end

    flush()

    export_existing_pdfs()

    alter table(:statements) do
      remove :data
    end

    create index(:statements, [:user_id, :bank])
    create index(:statements, [:user_id, :visited])
  end

  def down do
    alter table(:statements) do
      add :data, :binary
    end

    drop index(:statements, [:user_id, :bank])
    drop index(:statements, [:user_id, :visited])

    alter table(:statements) do
      remove :bank
      remove :directory
      remove :statement_number
      remove :statement_year
      remove :order_id
      remove :user_order
      remove :fetched_at
      remove :imported
      remove :visited
      remove :receipt_required
      remove :receipt_code
      remove :receipt_sent_at
      remove :identifiers
      remove :source
    end
  end

  defp export_existing_pdfs do
    rows =
      repo().query!("""
      SELECT s.id, s.user_id, s.data, s.filename, s.name, s.digest,
             s.statement_date, s.inserted_at, a.bank
      FROM statements s
      LEFT JOIN accounts a ON a.id = s.account_id
      """).rows

    Enum.each(rows, fn [id, user_id, data, filename, _name, digest, date, inserted_at, bank] ->
      bank = bank || "Ohne Bank"
      directory = Path.join(to_string(user_id), safe_segment(bank))
      file = file_name(filename, digest, date, inserted_at)

      path = Path.join([statements_dir(), directory, file])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, data)

      repo().query!(
        """
        UPDATE statements
        SET directory = ?, filename = ?, bank = ?, fetched_at = ?,
            imported = 1, source = 'import'
        WHERE id = ?
        """,
        [directory, file, bank, inserted_at, id]
      )
    end)
  end

  # Mirror of Finance.Statements.Storage.path_segment/1; migrations must not
  # depend on application code that may change later.
  defp safe_segment(value) do
    value
    |> to_string()
    |> String.replace(~r/[^A-Za-z0-9._-]+/, "_")
    |> String.trim("_")
    |> case do
      "" -> "unbekannt"
      segment -> String.slice(segment, 0, 80)
    end
  end

  defp file_name(filename, digest, date, inserted_at) do
    root =
      filename
      |> to_string()
      |> Path.rootname()
      |> safe_segment()

    suffix = String.slice(digest || "", 0, 8)
    date = date || inserted_at

    prefix =
      case date do
        %NaiveDateTime{} = value -> Calendar.strftime(value, "%Y-%m-%d")
        %Date{} = value -> Date.to_iso8601(value)
        _ -> "auszug"
      end

    "#{prefix}-#{root}-#{suffix}.pdf"
  end

  defp statements_dir do
    Application.get_env(:finance, :statements, [])[:dir] ||
      System.get_env("STATEMENTS_DIR") ||
      Path.join(System.user_home!(), ".finance/statements")
  end
end
