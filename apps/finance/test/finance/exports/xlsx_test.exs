defmodule Finance.Exports.XlsxTest do
  use ExUnit.Case, async: true

  alias Finance.Exports.Xlsx

  defp unzip(binary) do
    {:ok, files} = :zip.unzip(binary, [:memory])
    Map.new(files, fn {name, content} -> {to_string(name), content} end)
  end

  test "builds a zip package with all required OOXML parts" do
    files = Xlsx.build("Umsätze", ["A"], []) |> unzip()

    assert Map.keys(files) |> Enum.sort() == [
             "[Content_Types].xml",
             "_rels/.rels",
             "xl/_rels/workbook.xml.rels",
             "xl/styles.xml",
             "xl/workbook.xml",
             "xl/worksheets/sheet1.xml"
           ]

    assert files["xl/workbook.xml"] =~ ~s|<sheet name="Umsätze"|

    for {_name, xml} <- files do
      {_doc, _} = xml |> :binary.bin_to_list() |> :xmerl_scan.string(quiet: true)
    end
  end

  test "renders typed cells" do
    rows = [["a & b", Decimal.new("-42.50"), ~D[2026-01-15], {:number, Decimal.new("1.5")}, nil]]
    sheet = Xlsx.build("S", ["Text", "Betrag", "Datum", "Stück", "Leer"], rows) |> unzip()
    sheet = sheet["xl/worksheets/sheet1.xml"]

    assert sheet =~ ~s|<c t="inlineStr" s="3"><is><t xml:space="preserve">Text</t></is></c>|
    assert sheet =~ ~s|<t xml:space="preserve">a &amp; b</t>|
    assert sheet =~ ~s|<c s="1"><v>-42.50</v></c>|
    # 2026-01-15 is Excel serial day 46037
    assert sheet =~ ~s|<c s="2"><v>46037</v></c>|
    assert sheet =~ ~s|<c><v>1.5</v></c><c/>|
  end
end
