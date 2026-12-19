defmodule FinanceWeb.TransactionController do
  use FinanceWeb, :controller

  alias Finance.Exports.Camt053
  alias Finance.Exports.Mt940
  alias Finance.Exports.Ofx
  alias Finance.Exports.Statement
  alias Finance.Exports.TransactionsXlsx
  alias Finance.Transactions
  alias Finance.Transactions.CsvExporter

  # format => {extension, content type}
  @formats %{
    "csv" => {"csv", "text/csv; charset=utf-8"},
    "xlsx" => {"xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"},
    "ofx" => {"ofx", "application/x-ofx"},
    "mt940" => {"sta", "text/plain; charset=us-ascii"},
    "camt053" => {"xml", "application/xml; charset=utf-8"}
  }

  @doc """
  Sends a download of all transactions matching the (optional) filter in the
  URL. Same parameter shape as the `/transactions` LiveView so "what you see
  is what you export" works by hitting `/transactions/export/:format` (or the
  legacy `/transactions.csv`) with the same query string.

  Formats: `csv`, `xlsx`, `ofx`, `mt940`, `camt053`. Unknown formats get a 404.

  Recognized params (all optional, all combinable):
    * `group_id`    — integer, or `"none"` for bookings without a category
    * `account_id`  — integer, or the string "unassigned" for no-account rows
    * `from`        — ISO date (booking_date >= from)
    * `to`          — ISO date (booking_date <= to)
    * `q`           — full-text search on payee/payer/purpose
    * `account_group_id` — integer, accounts of that group and its subgroups
    * `min_amount` / `max_amount` — bounds on the absolute amount
    * `status`      — `"booked"` or `"pending"`
  """
  def export(conn, params) do
    format = Map.get(params, "format", "csv")

    case Map.fetch(@formats, format) do
      {:ok, {extension, content_type}} ->
        body = render_export(format, conn.assigns.current_scope, filter_opts(params))

        conn
        |> put_resp_content_type(content_type, nil)
        |> put_resp_header(
          "content-disposition",
          ~s|attachment; filename="#{filename(extension)}"|
        )
        |> send_resp(200, body)

      :error ->
        send_resp(conn, 404, "Unknown export format")
    end
  end

  defp render_export(format, scope, opts) do
    # CSV/XLSX are data exports: the parts carry the split categories, the
    # parent would double-count. OFX/MT940/camt are account statements: keep
    # the original bank booking (parent) and leave the parts out.
    transactions =
      case format do
        format when format in ["ofx", "mt940", "camt053"] ->
          Transactions.list_transactions(scope, Keyword.put(opts, :splits, :top))

        _ ->
          Transactions.list_transactions(scope, Keyword.put(opts, :splits, :counted))
      end

    case format do
      "csv" -> CsvExporter.export(transactions)
      "xlsx" -> TransactionsXlsx.export(transactions)
      "ofx" -> scope |> Statement.build(transactions, opts) |> Ofx.export()
      "mt940" -> scope |> Statement.build(transactions, opts) |> Mt940.export()
      "camt053" -> scope |> Statement.build(transactions, opts) |> Camt053.export()
    end
  end

  defp filter_opts(params) do
    []
    |> add_group(params["group_id"])
    |> add_account(params["account_id"])
    |> add_date(:from_date, params["from"])
    |> add_date(:to_date, params["to"])
    |> add_search(params["q"])
    |> add_unchecked(params["unchecked"])
    |> add_int(:account_group_id, params["account_group_id"])
    |> add_amount(:min_amount, params["min_amount"])
    |> add_amount(:max_amount, params["max_amount"])
    |> add_status(params["status"])
  end

  defp add_amount(opts, key, value) when is_binary(value) do
    case Decimal.parse(value) do
      {d, ""} -> Keyword.put(opts, key, Decimal.abs(d))
      _ -> opts
    end
  end

  defp add_amount(opts, _key, _value), do: opts

  defp add_status(opts, "booked"), do: Keyword.put(opts, :status, :booked)
  defp add_status(opts, "pending"), do: Keyword.put(opts, :status, :pending)
  defp add_status(opts, _value), do: opts

  defp filename(extension) do
    "transactions-#{Date.utc_today() |> Date.to_iso8601()}.#{extension}"
  end

  defp add_unchecked(opts, value) when value in ["1", "true"],
    do: Keyword.put(opts, :unchecked, true)

  defp add_unchecked(opts, _value), do: opts

  # `"none"` selects bookings without a category, like in the LiveView filter.
  defp add_group(opts, "none"), do: Keyword.put(opts, :group_id, :none)
  defp add_group(opts, value), do: add_int(opts, :group_id, value)

  defp add_int(opts, _key, nil), do: opts
  defp add_int(opts, _key, ""), do: opts

  defp add_int(opts, key, value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> Keyword.put(opts, key, n)
      _ -> opts
    end
  end

  defp add_date(opts, _key, nil), do: opts
  defp add_date(opts, _key, ""), do: opts

  defp add_date(opts, key, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> Keyword.put(opts, key, d)
      _ -> opts
    end
  end

  defp add_search(opts, nil), do: opts
  defp add_search(opts, ""), do: opts
  defp add_search(opts, term) when is_binary(term), do: Keyword.put(opts, :search, term)

  defp add_account(opts, nil), do: opts
  defp add_account(opts, ""), do: opts
  defp add_account(opts, "unassigned"), do: Keyword.put(opts, :account_id, :unassigned)
  defp add_account(opts, value) when is_binary(value), do: add_int(opts, :account_id, value)
end
