defmodule FinanceWeb.TransactionImportLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Transactions

  @header "Buchungsdatum;Wertstellung;Status;Zahlungspflichtige*r;Zahlungsempfänger*in;Verwendungszweck;Umsatztyp;IBAN;Betrag (€);Gläubiger-ID;Mandatsreferenz;Kundenreferenz"

  describe "Index" do
    test "renders upload form", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/transactions/import")

      assert html =~ "Datei-Import"
      assert html =~ "Datei auswählen"
    end

    test "imports a valid CSV file and inserts transactions", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      csv =
        Enum.join(
          [
            @header,
            "15.01.2026;16.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89370400440532013000;-42,50;;;",
            "16.01.2026;16.01.2026;Gebucht;;Supermarkt;Einkauf;Lastschrift;DE89370400440532013000;-23,99;;;"
          ],
          "\n"
        )

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "umsaetze.csv", content: csv, type: "text/csv"}
        ])

      assert render_upload(file, "umsaetze.csv") =~ "umsaetze.csv"

      html = render_submit(view, "import", %{})

      assert html =~ "2"
      assert html =~ "Zeilen importiert"
      assert length(Transactions.list_transactions(scope)) == 2
    end

    test "a re-import reports the known bookings as skipped", %{conn: conn, scope: scope} do
      csv =
        Enum.join(
          [
            @header,
            "15.01.2026;16.01.2026;Gebucht;;Stadtwerke;Strom;Lastschrift;DE89370400440532013000;-42,50;;;",
            "16.01.2026;16.01.2026;Gebucht;;Supermarkt;Einkauf;Lastschrift;DE89370400440532013000;-23,99;;;"
          ],
          "\n"
        )

      import_csv = fn ->
        {:ok, view, _html} = live(conn, ~p"/transactions/import")

        file =
          file_input(view, "#csv-upload-form", :csv, [
            %{name: "umsaetze.csv", content: csv, type: "text/csv"}
          ])

        render_upload(file, "umsaetze.csv")
        render_submit(view, "import", %{})
        view
      end

      first = import_csv.()
      assert first |> element("#import-imported") |> render() =~ "2"
      refute has_element?(first, "#import-skipped")

      second = import_csv.()
      assert second |> element("#import-imported") |> render() =~ "0"
      assert second |> element("#import-skipped") |> render() =~ "2"
      assert length(Transactions.list_transactions(scope)) == 2
    end

    test "names the PayPal format in the result", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      columns =
        ~w(Datum Name Typ Status Währung Netto Transaktionscode Artikelbezeichnung Betreff Rechnungsnummer) ++
          ["Auswirkung auf Guthaben"]

      row =
        ["04.01.2026", "Streaming GmbH", "Zahlung", "Abgeschlossen", "EUR", "-6,99"] ++
          ["1AA11111AA1111111", "Abo", "Abo", "INV-1", "Soll"]

      csv =
        Enum.map_join([columns, row], "\r\n", fn fields ->
          Enum.map_join(fields, ",", &~s("#{&1}"))
        end)

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "paypal.csv", content: csv, type: "text/csv"}
        ])

      render_upload(file, "paypal.csv")

      assert render_submit(view, "import", %{}) =~ "Format: PayPal"
    end

    test "reports invalid rows with line number", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      csv =
        Enum.join(
          [
            @header,
            "15.01.2026;15.01.2026;Gebucht;;X;Y;Z;DE89;-10,00;;;",
            "kaputt;15.01.2026;Gebucht;;X;Y;Z;DE89;-1,00;;;"
          ],
          "\n"
        )

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "bad.csv", content: csv, type: "text/csv"}
        ])

      render_upload(file, "bad.csv")
      html = render_submit(view, "import", %{})

      assert html =~ "Zeile 3"
      assert html =~ "ungültiges Datum"
      assert length(Transactions.list_transactions(scope)) == 1
    end

    test "rejects non-CSV files", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "image.png", content: "fake", type: "image/png"}
        ])

      assert {:error, [[_, :not_accepted]]} = render_upload(file, "image.png")
    end

    test "rejects files larger than 5 MB", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      oversized = :binary.copy(<<"x">>, 5_000_001)

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "big.csv", content: oversized, type: "text/csv"}
        ])

      assert {:error, [[_, :too_large]]} = render_upload(file, "big.csv")
    end

    test "rejects more than one file at once", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "a.csv", content: @header, type: "text/csv"},
          %{name: "b.csv", content: @header, type: "text/csv"}
        ])

      assert {:error, errors} = render_upload(file, "a.csv")
      assert Enum.any?(errors, fn [_ref, reason] -> reason == :too_many_files end)
    end

    test "renders German error message when a file is too large", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      oversized = :binary.copy(<<"x">>, 5_000_001)

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "big.csv", content: oversized, type: "text/csv"}
        ])

      render_upload(file, "big.csv")
      assert render(view) =~ "Datei ist zu groß"
    end

    test "cancel-upload removes a pending file", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      file =
        file_input(view, "#csv-upload-form", :csv, [
          %{name: "umsaetze.csv", content: @header, type: "text/csv"}
        ])

      render_upload(file, "umsaetze.csv")
      assert render(view) =~ "umsaetze.csv"

      view
      |> element("button[phx-click='cancel-upload']")
      |> render_click()

      refute render(view) =~ "umsaetze.csv"
    end

    test "validate event is a no-op", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/transactions/import")

      assert view
             |> element("#csv-upload-form")
             |> render_change(%{}) =~ "Datei-Import"
    end
  end
end
