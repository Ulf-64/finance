defmodule Finance.Exports.TaxReport do
  @moduledoc """
  Export of one tax year: the capital income estimate of
  `Finance.Tax.year_report/2` plus the deductible items of
  `Finance.Tax.Deductions.year/2`.

  The .xlsx has the sheets "Übersicht", "Kapitalerträge" and "Absetzbare
  Ausgaben"; the CSV holds the same rows in one table with a section column.
  Expenses are positive amounts. Plain sums for the user to check, no tax
  advice.
  """

  alias Finance.Exports.Xlsx

  NimbleCSV.define(__MODULE__.Encoder, separator: ";", escape: "\"")

  @note "Ohne Gewähr: Summen aus deinen Buchungen und Depots. Bitte prüfe sie vor der Steuererklärung."

  @doc "Renders the year as an .xlsx workbook."
  def xlsx(report, deductions) do
    Xlsx.build_sheets([
      {"Übersicht", ["Posten", "Betrag (€)"], summary_rows(report, deductions)},
      {"Kapitalerträge",
       ["Datum", "Art", "Name", "ISIN", "Betrag (€)", "Einbehaltene Steuer (€)"],
       capital_rows(report)},
      {"Absetzbare Ausgaben",
       ["Posten", "Datum", "Kategorie", "Empfänger", "Verwendungszweck", "Betrag (€)"],
       deduction_rows(deductions)}
    ])
  end

  @doc "Renders the year as one CSV table (German number format, `;`-separated)."
  def csv(report, deductions) do
    summary =
      for [label, amount] <- summary_rows(report, deductions),
          do: ["Übersicht", label, nil, nil, amount]

    capital =
      for [date, kind, name, isin, amount, _withheld] <- capital_rows(report),
          do: [
            "Kapitalerträge",
            kind,
            date,
            Enum.join(Enum.reject([name, isin], &is_nil/1), " "),
            amount
          ]

    deductions =
      for [item, date, category, payee, purpose, amount] <- deduction_rows(deductions),
          do: ["Absetzbare Ausgaben", item, date, describe(category, payee, purpose), amount]

    [
      ["Abschnitt", "Posten", "Datum", "Beschreibung", "Betrag (€)"]
      | summary ++ capital ++ deductions
    ]
    |> Enum.map(fn row -> Enum.map(row, &csv_cell/1) end)
    |> __MODULE__.Encoder.dump_to_iodata()
    |> IO.iodata_to_binary()
  end

  defp summary_rows(%{estimate: e}, %{items: items}) do
    [
      ["Kapitalerträge nach Verrechnung", e.income],
      ["Sparer-Pauschbetrag genutzt", e.allowance_used],
      ["Steuerpflichtig nach Pauschbetrag", e.taxable],
      ["Geschätzte Steuer", e.tax.total],
      ["Auf Zinsen und Dividenden schon einbehalten", e.withheld]
    ] ++
      Enum.map(items, &["#{&1.label} (#{&1.reference})", &1.total]) ++
      [[@note, nil]]
  end

  defp capital_rows(%{sales: sales, incomes: incomes}) do
    sale_rows =
      for sale <- sales do
        [
          DateTime.to_date(sale.trade.executed_at),
          "Verkauf",
          sale.trade.name,
          sale.trade.isin,
          sale.gain_eur,
          nil
        ]
      end

    income_rows =
      for income <- incomes do
        [
          income.received_on,
          kind(income.kind),
          nil,
          income.isin,
          income.gross_eur,
          income.tax_withheld_eur
        ]
      end

    Enum.sort_by(sale_rows ++ income_rows, &hd/1, Date)
  end

  defp deduction_rows(%{items: items}) do
    for item <- items, b <- Enum.reverse(item.bookings) do
      [
        item.label,
        b.booking_date,
        b.category,
        b.payee || b.payer,
        b.purpose,
        Decimal.negate(b.amount)
      ]
    end
  end

  defp kind("interest"), do: "Zinsen"
  defp kind("dividend"), do: "Dividende"
  defp kind("distribution"), do: "Ausschüttung"
  defp kind("vorabpauschale"), do: "Vorabpauschale"
  defp kind(other), do: other

  defp describe(category, payee, purpose),
    do: [category, payee, purpose] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")

  defp csv_cell(nil), do: ""
  defp csv_cell(s) when is_binary(s), do: s
  defp csv_cell(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")

  defp csv_cell(%Decimal{} = d),
    do: d |> Decimal.round(2) |> Decimal.to_string(:normal) |> String.replace(".", ",")
end
