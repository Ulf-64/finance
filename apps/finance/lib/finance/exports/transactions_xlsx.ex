defmodule Finance.Exports.TransactionsXlsx do
  @moduledoc """
  Renders transactions as an .xlsx workbook with the same columns as the CSV
  export (`Finance.Transactions.CsvExporter`), but with real date and number
  cells so the sheet can be sorted and summed right away.

  Transactions must come with `:group` preloaded.
  """

  alias Finance.Exports.Xlsx
  alias Finance.Transactions.CsvExporter

  @spec export([Finance.Transaction.t()]) :: binary()
  def export(transactions) do
    Xlsx.build("Umsätze", CsvExporter.header(), Enum.map(transactions, &row/1))
  end

  defp row(t) do
    [
      t.booking_date,
      t.value_date,
      t.status,
      t.payer,
      t.payee,
      t.purpose,
      t.transaction_type,
      t.iban,
      t.amount,
      t.creditor_id,
      t.mandate_reference,
      t.customer_reference,
      category(t),
      t.original_amount,
      t.original_currency,
      t.exchange_rate,
      t.charges,
      t.charges_currency
    ]
  end

  defp category(%{group: %{name: name}}) when is_binary(name), do: name
  defp category(_), do: nil
end
