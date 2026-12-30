defmodule Finance.Exports.Xlsx do
  @moduledoc """
  Writes an Office Open XML workbook (.xlsx) without external
  dependencies: the package is assembled from static XML parts and zipped
  with Erlang's `:zip`.

  Cell values:
    * `nil`                → empty cell
    * `String.t()`         → inline string
    * `Decimal.t()`        → number formatted with two decimals (`#,##0.00`)
    * `{:number, number}`  → number in the general format (e.g. share counts)
    * `Date.t()`           → date (serial number with a date format)

  The first row of each sheet is rendered bold and frozen as the header.
  """

  alias Finance.Exports.Xml

  # Style indexes into cellXfs below.
  @style_amount 1
  @style_date 2
  @style_header 3

  @root_rels """
  <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
  <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
  """

  @styles """
  <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
  <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs></styleSheet>
  """

  # Excel's day zero (accounting for the 1900 leap-year bug).
  @epoch ~D[1899-12-30]

  @doc "Builds an .xlsx binary with one sheet named `sheet_name` holding `[header | rows]`."
  @spec build(String.t(), [String.t()], [[term()]]) :: binary()
  def build(sheet_name, header, rows), do: build_sheets([{sheet_name, header, rows}])

  @doc "Builds an .xlsx binary with one sheet per `{name, header, rows}`, in order."
  @spec build_sheets([{String.t(), [String.t()], [[term()]]}]) :: binary()
  def build_sheets([_ | _] = sheets) do
    numbered = Enum.with_index(sheets, 1)

    files =
      [
        {~c"[Content_Types].xml", content_types(numbered)},
        {~c"_rels/.rels", @root_rels},
        {~c"xl/workbook.xml", workbook(numbered)},
        {~c"xl/_rels/workbook.xml.rels", workbook_rels(numbered)},
        {~c"xl/styles.xml", @styles}
      ] ++
        for {{_name, header, rows}, n} <- numbered do
          {~c"xl/worksheets/sheet#{n}.xml", sheet(header, rows)}
        end

    {:ok, {_name, binary}} = :zip.create(~c"export.xlsx", files, [:memory])
    binary
  end

  defp content_types(numbered) do
    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n|,
      ~s|<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">|,
      ~s|<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>|,
      ~s|<Default Extension="xml" ContentType="application/xml"/>|,
      ~s|<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>|,
      for {_sheet, n} <- numbered do
        ~s|<Override PartName="/xl/worksheets/sheet#{n}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>|
      end,
      ~s|<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>\n|
    ])
  end

  # Sheets use relationship ids rId1..rIdN; styles come after them.
  defp workbook_rels(numbered) do
    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n|,
      ~s|<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">|,
      for {_sheet, n} <- numbered do
        ~s|<Relationship Id="rId#{n}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet#{n}.xml"/>|
      end,
      ~s|<Relationship Id="rId#{length(numbered) + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>|,
      "</Relationships>\n"
    ])
  end

  defp workbook(numbered) do
    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n|,
      ~s|<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" |,
      ~s|xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">|,
      "<sheets>",
      for {{name, _header, _rows}, n} <- numbered do
        ~s|<sheet name="#{Xml.escape(name)}" sheetId="#{n}" r:id="rId#{n}"/>|
      end,
      "</sheets></workbook>"
    ])
  end

  defp sheet(header, rows) do
    header_row = ["<row>", Enum.map(header, &cell(&1, @style_header)), "</row>"]
    body = Enum.map(rows, fn row -> ["<row>", Enum.map(row, &cell(&1, nil)), "</row>"] end)

    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n|,
      ~s|<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">|,
      ~s|<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" state="frozen"/></sheetView></sheetViews>|,
      "<sheetData>",
      header_row,
      body,
      "</sheetData></worksheet>"
    ])
  end

  defp cell(nil, _style), do: "<c/>"
  defp cell("", _style), do: "<c/>"

  defp cell(value, style) when is_binary(value) do
    [
      ~s|<c t="inlineStr"|,
      style_attr(style),
      ~s|><is><t xml:space="preserve">|,
      Xml.escape(value),
      "</t></is></c>"
    ]
  end

  defp cell(%Decimal{} = d, _style),
    do: [~s|<c s="#{@style_amount}"><v>|, Decimal.to_string(d, :normal), "</v></c>"]

  defp cell({:number, %Decimal{} = d}, _style),
    do: ["<c><v>", Decimal.to_string(d, :normal), "</v></c>"]

  defp cell({:number, n}, _style) when is_number(n), do: ["<c><v>", to_string(n), "</v></c>"]

  defp cell(%Date{} = date, _style),
    do: [~s|<c s="#{@style_date}"><v>|, Integer.to_string(Date.diff(date, @epoch)), "</v></c>"]

  defp style_attr(nil), do: ""
  defp style_attr(style), do: ~s| s="#{style}"|
end
