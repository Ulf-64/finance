defmodule Finance.Statements.SourceStub do
  @moduledoc """
  Deterministic statement source for tests. No bank, no network.

  Configure with `put_result/1` (process-local, preferred) or
  `Application.put_env(:finance, :statements_stub_result, result)` for jobs
  that run in another process. Entries may carry raw `:data`; the stub writes
  it to a temporary file and returns the `:path`, like the real source.
  """

  @behaviour Finance.Statements.Source

  @impl true
  def fetch(_scope, _account, _opts) do
    result =
      Process.get(:statements_source_result) ||
        Application.get_env(:finance, :statements_stub_result) ||
        {:ok, %{entries: []}}

    materialize(result)
  end

  def put_result(result), do: Process.put(:statements_source_result, result)

  def put_error(reason), do: put_result({:error, reason})

  defp materialize({:ok, %{entries: entries} = result}) do
    {:ok, %{result | entries: Enum.map(entries, &materialize_entry/1)}}
  end

  defp materialize(other), do: other

  defp materialize_entry(%{data: data} = entry) do
    path =
      Path.join(
        System.tmp_dir!(),
        "statements-stub-#{System.unique_integer([:positive])}.pdf"
      )

    File.write!(path, data)
    entry |> Map.delete(:data) |> Map.put(:path, path)
  end

  defp materialize_entry(entry), do: entry
end
