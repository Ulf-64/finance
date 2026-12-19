defmodule Finance.Statements.Source do
  @moduledoc """
  Retrieval backend for statement PDFs.

  Implementations return temporary PDF files and metadata; the context stores
  them, deduplicates them and removes the temporary files. Swapped to a stub
  in tests (`config :finance, :statements_source`).
  """

  alias Finance.Account
  alias Finance.Accounts.Scope

  @type entry :: %{
          required(:path) => String.t(),
          optional(:filename) => String.t() | nil,
          optional(:name) => String.t() | nil,
          optional(:statement_number) => integer() | nil,
          optional(:statement_year) => integer() | nil,
          optional(:statement_date) => Date.t() | nil,
          optional(:order_id) => integer() | nil,
          optional(:identifiers) => [String.t()],
          optional(:receipt_required) => boolean(),
          optional(:receipt_code) => String.t() | nil
        }

  @type result :: {:ok, %{entries: [entry()]}} | {:error, term()}

  @callback fetch(scope :: Scope.t(), account :: Account.t(), opts :: keyword()) :: result()
end
