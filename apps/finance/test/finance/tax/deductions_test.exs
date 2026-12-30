defmodule Finance.Tax.DeductionsTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts.Scope
  alias Finance.Exports.TaxReport
  alias Finance.Repo
  alias Finance.Tax
  alias Finance.Tax.Deductions

  setup do
    scope = Scope.for_user(user_fixture())
    donations = group_fixture(scope, "Spenden")
    craftsmen = group_fixture(scope, "Handwerker")
    other = group_fixture(scope, "Lebensmittel")

    :ok =
      Deductions.put_items(scope, %{
        donations.id => "donations",
        craftsmen.id => "craftsmen",
        other.id => ""
      })

    %{scope: scope, donations: donations, craftsmen: craftsmen, other: other}
  end

  defp booking(scope, group, date, amount, attrs \\ %{}) do
    transaction_fixture(
      scope,
      Map.merge(
        %{group_id: group.id, booking_date: date, value_date: date, amount: amount},
        attrs
      )
    )
  end

  defp item(report, key), do: Enum.find(report.items, &(&1.key == key))

  test "sums expenses per item within the calendar year", ctx do
    %{scope: scope, donations: donations, craftsmen: craftsmen, other: other} = ctx

    booking(scope, donations, ~D[2026-01-01], "-50.00")
    booking(scope, donations, ~D[2026-12-31], "-25.50")
    # A refund reduces the sum.
    booking(scope, donations, ~D[2026-06-01], "10.00")
    # Outside the year.
    booking(scope, donations, ~D[2025-12-31], "-100.00")
    booking(scope, donations, ~D[2027-01-01], "-100.00")
    booking(scope, craftsmen, ~D[2026-03-10], "-480.00")
    # Unmapped category and foreign currency do not count.
    booking(scope, other, ~D[2026-03-10], "-99.00")
    booking(scope, donations, ~D[2026-03-10], "-70.00", %{currency: "USD"})

    report = Deductions.year(scope, 2026)

    assert Enum.map(report.items, & &1.key) == ["donations", "craftsmen"]
    assert Decimal.equal?(item(report, "donations").total, Decimal.new("65.50"))
    assert length(item(report, "donations").bookings) == 3
    assert item(report, "donations").categories == ["Spenden"]
    assert Decimal.equal?(item(report, "craftsmen").total, Decimal.new("480.00"))
  end

  test "counts split parts, not the split parent", %{scope: scope, donations: donations} do
    parent = booking(scope, donations, ~D[2026-05-05], "-100.00")
    parent |> Ecto.Changeset.change(splitted: 1) |> Repo.update!()
    booking(scope, donations, ~D[2026-05-05], "-30.00", %{splitted: 2})

    assert Decimal.equal?(
             item(Deductions.year(scope, 2026), "donations").total,
             Decimal.new("30.00")
           )
  end

  test "lists only mapped items and rejects unknown keys", %{scope: scope, other: other} do
    assert Deductions.year(scope, 2026).items |> Enum.map(& &1.key) == ["donations", "craftsmen"]
    assert {:error, :unknown_item} = Deductions.put_items(scope, %{other.id => "holidays"})
    assert Repo.get!(Finance.TransactionGroup, other.id).tax_item == nil
  end

  test "does not touch categories of other users", %{donations: donations} do
    other_scope = Scope.for_user(user_fixture())
    :ok = Deductions.put_items(other_scope, %{donations.id => "work_equipment"})
    assert Repo.get!(Finance.TransactionGroup, donations.id).tax_item == "donations"
  end

  describe "export" do
    setup %{scope: scope, donations: donations} do
      booking(scope, donations, ~D[2026-04-01], "-50.00", %{payee: "Tierheim e.V."})
      %{report: Tax.year_report(scope, 2026), deductions: Deductions.year(scope, 2026)}
    end

    test "xlsx has the three sheets and the sums", %{report: report, deductions: deductions} do
      {:ok, files} = :zip.unzip(TaxReport.xlsx(report, deductions), [:memory])
      files = Map.new(files, fn {name, body} -> {to_string(name), body} end)

      workbook = files["xl/workbook.xml"]
      assert workbook =~ ~s(name="Übersicht")
      assert workbook =~ ~s(name="Kapitalerträge")
      assert workbook =~ ~s(name="Absetzbare Ausgaben")

      assert files["xl/worksheets/sheet1.xml"] =~ "Spenden und Mitgliedsbeiträge (§ 10b EStG)"

      assert files["xl/worksheets/sheet1.xml"] =~
               ~r{\(§ 10b EStG\)</t></is></c><c s="1"><v>50(\.00)?</v>}

      assert files["xl/worksheets/sheet1.xml"] =~ "Ohne Gewähr"
      assert files["xl/worksheets/sheet3.xml"] =~ "Tierheim e.V."
      assert files["[Content_Types].xml"] =~ "sheet3.xml"
    end

    test "csv holds the same rows with a section column", %{
      report: report,
      deductions: deductions
    } do
      csv = TaxReport.csv(report, deductions)

      assert csv =~ "Abschnitt;Posten;Datum;Beschreibung;Betrag (€)"
      assert csv =~ "Übersicht;Spenden und Mitgliedsbeiträge (§ 10b EStG);;;50,00"

      assert csv =~
               "Absetzbare Ausgaben;Spenden und Mitgliedsbeiträge;01.04.2026;Spenden · Tierheim e.V."
    end
  end
end
