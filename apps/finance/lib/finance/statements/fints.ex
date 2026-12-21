defmodule Finance.Statements.FinTS do
  @moduledoc """
  Fetches statement PDFs with the native FinTS client
  (SPECIFICATION.md §8.6.1.1, §8.6.1.2).

  `Finance.Banking.FinTSClient` lists the bank's statements (`HKKAU`) and
  downloads new ones as PDF (`HKEKA` with format PDF), or asks for the
  statements not retrieved yet (`HKEKP`, e.g. DKB). The source writes the
  PDFs into a temporary directory and returns their metadata; the context
  stores them through `Finance.Statements`.

  The receipt message (`HKQTG`) is not implemented yet, so a required receipt
  is recorded (`receipt_required`) but not sent to the bank. Everything else —
  the original PDF, identifiers and the local read mark — works as described in
  §8.6.1.4.
  """

  @behaviour Finance.Statements.Source

  import Ecto.Query

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Banking.FinTSClient
  alias Finance.Repo
  alias Finance.Statement
  alias Finance.Statements.Storage

  @doc """
  Retrieves new statement PDFs for one account.

  Options: `:on_challenge` (PIN/TAN callback), `:on_log`. An automatic run
  without a challenge handler fails with `{:challenge_failed,
  :no_challenge_handler}` instead of prompting nobody.
  """
  @impl true
  def fetch(%Scope{} = scope, %Account{} = account, opts \\ []) do
    with {:ok, temp} <- Storage.temp_dir() do
      known = known(scope, account)

      result =
        scope
        |> FinTSClient.fetch_statements(account, Keyword.put(opts, :known, known))
        |> materialize(temp)

      case result do
        {:ok, _fetched} = ok ->
          ok

        {:error, _reason} = error ->
          File.rm_rf(temp)
          error
      end
    end
  end

  defp materialize({:ok, statements}, temp) do
    case write_entries(statements, temp) do
      {:ok, entries} -> {:ok, %{entries: entries, temp_dir: temp}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp materialize({:error, _reason} = error, _temp), do: error

  defp write_entries(statements, temp) do
    statements
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {statement, index}, {:ok, acc} ->
      filename = filename(statement, index)

      case File.write(Path.join(temp, filename), statement.data) do
        :ok ->
          {:cont, {:ok, [entry(statement, filename, temp) | acc]}}

        {:error, reason} ->
          {:halt, {:error, {:statements_file, reason}}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp entry(statement, filename, temp) do
    %{
      path: Path.join(temp, filename),
      filename: filename,
      name: statement.name,
      statement_number: statement.number,
      statement_year: statement.year,
      statement_date: statement.date,
      order_id: statement.number,
      identifiers: statement.identifiers,
      receipt_required: statement.receipt_required,
      receipt_code: statement.receipt_code
    }
  end

  defp filename(%{year: year, number: number}, _index)
       when is_integer(year) and is_integer(number) do
    "#{year}-#{String.pad_leading(Integer.to_string(number), 5, "0")}.pdf"
  end

  # Year and number are optional in the bank's answer; without them the
  # position in the batch keeps the files apart.
  defp filename(_statement, index), do: "statement-#{index}.pdf"

  defp known(scope, account) do
    Statement
    |> where(
      [s],
      s.user_id == ^scope.user.id and s.account_id == ^account.id and
        not is_nil(s.statement_number) and not is_nil(s.statement_year)
    )
    |> select([s], {s.statement_year, s.statement_number})
    |> Repo.all()
  end
end
