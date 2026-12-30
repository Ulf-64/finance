defmodule FinanceWeb.TaxController do
  use FinanceWeb, :controller

  alias Finance.Exports.TaxReport
  alias Finance.Tax
  alias Finance.Tax.Deductions

  @doc """
  Sends the tax year report (capital income and deductible items) of
  `?jahr=` (default: this year) as `csv` or `xlsx`; other formats get a 404.
  """
  def export(conn, %{"format" => format} = params) when format in ["csv", "xlsx"] do
    scope = conn.assigns.current_scope
    year = parse_year(params["jahr"])
    report = Tax.year_report(scope, year)
    deductions = Deductions.year(scope, year)

    filename = "steuern-#{year}.#{format}"

    case format do
      "csv" ->
        send_download(conn, {:binary, TaxReport.csv(report, deductions)},
          filename: filename,
          charset: "utf-8"
        )

      "xlsx" ->
        send_download(conn, {:binary, TaxReport.xlsx(report, deductions)}, filename: filename)
    end
  end

  def export(conn, _params), do: send_resp(conn, 404, "Unknown export format")

  defp parse_year(value) when is_binary(value) do
    case Integer.parse(value) do
      {year, ""} when year in 2000..2100 -> year
      _ -> Date.utc_today().year
    end
  end

  defp parse_year(_), do: Date.utc_today().year
end
