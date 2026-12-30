defmodule FinanceWeb.MerchantLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Merchants
  alias Finance.Merchants.Assignments
  alias Finance.Merchants.Catalog
  alias Finance.Merchants.IconSourceStub

  @png IconSourceStub.png()

  defp booking(scope, payee, purpose) do
    {:ok, tx} =
      Finance.Transactions.create_transaction(scope, %{
        booking_date: ~D[2026-05-10],
        payee: payee,
        payer: "ISSUER",
        purpose: purpose,
        amount: "-12.34",
        status: "Gebucht"
      })

    tx
  end

  describe "merchant assignments" do
    test "creates an assignment that moves matching bookings to the merchant", %{
      conn: conn,
      scope: scope
    } do
      tx = booking(scope, "Musterbank AG", "GIROCARD TERMINAL 66123456 2026-05-10")
      booking(scope, "Musterbank AG", "GIROCARD TERMINAL 66999999 2026-05-10")

      {:ok, view, _html} = live(conn, ~p"/merchants?#{%{assign: "purpose:66123456"}}")

      assert has_element?(view, "#assignment-matches", "Passt auf 1 Buchungen.")

      view
      |> form("#assignment-form",
        assignment: %{expression: "purpose:66123456", name: "Bäckerei Korn"}
      )
      |> render_submit()

      assert has_element?(view, "#flash-info", "1 Buchungen geändert")
      refute has_element?(view, "#assignment-form")
      assert has_element?(view, "#merchant-assignments li", "Bäckerei Korn")
      assert has_element?(view, ~s([id="merchant-BÄCKEREI"]))
      assert has_element?(view, "#merchant-MUSTERBANK")
      assert Finance.Repo.get!(Finance.Transaction, tx.id).merchant == "Bäckerei Korn"
    end

    test "shows expression errors and deletes assignments", %{conn: conn, scope: scope} do
      tx = booking(scope, "Musterbank AG", "TERMINAL 66123456")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#new-assignment-button") |> render_click()

      view
      |> form("#assignment-form", assignment: %{expression: "purpose:", name: "Korn"})
      |> render_submit()

      assert has_element?(view, "#assignment-form", "fehlt ein Suchbegriff")

      {:ok, assignment, 1} =
        Assignments.create(scope, %{
          "expression" => "purpose:66123456",
          "name" => "Korn"
        })

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#delete-assignment-#{assignment.id}") |> render_click()

      refute has_element?(view, "#assignment-#{assignment.id}")
      assert Finance.Repo.get!(Finance.Transaction, tx.id).merchant == nil
    end
  end

  describe "index" do
    test "lists merchants derived from bookings, most frequent first", %{
      conn: conn,
      scope: scope
    } do
      booking(scope, "EDEKA.KELS.0432/MUELHEIM", "Einkauf 1")
      booking(scope, "EDK.LMM.PASCHMANN/MUELHEIM.RUHR", "Einkauf 2")
      booking(scope, "ALDI.SUED/Muelheim.an.d", "Einkauf 3")

      {:ok, view, html} = live(conn, ~p"/merchants")

      # Both Edeka spellings collapse into one entry with two bookings.
      assert has_element?(view, "#merchant-EDEKA")
      assert has_element?(view, "#merchant-ALDI")
      assert render(element(view, "#merchant-EDEKA")) =~ "2 Buchungen"
      assert render(element(view, "#merchant-ALDI")) =~ "1 Buchung"

      # Edeka is in the catalogue but not fetched yet.
      assert html =~ "im Katalog, noch nicht geladen"
    end

    test "shows an empty state without bookings", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/merchants")
      assert html =~ "Noch keine Buchungen"
    end
  end

  describe "display name" do
    test "defaults to the full counterparty name and can be renamed", %{
      conn: conn,
      scope: scope
    } do
      booking(scope, "Trade Republic Bank/Berlin", "Sparplan 1")
      booking(scope, "Trade Republic Bank/Berlin", "Sparplan 2")
      booking(scope, "TRADE.REPUBLIC", "Sparplan 3")

      {:ok, view, _html} = live(conn, ~p"/merchants")

      # The most frequent spelling wins, without the address after the slash.
      assert render(element(view, "#merchant-TRADE")) =~ "Trade Republic Bank"

      view |> element("#edit-name-TRADE") |> render_click()

      html =
        view
        |> form("#merchant-name-form-TRADE", %{"name" => "Trade Republic (Depot)"})
        |> render_submit()

      assert html =~ "Name gespeichert."
      assert render(element(view, "#merchant-TRADE")) =~ "Trade Republic (Depot)"
      assert Merchants.list_names(scope) == %{"TRADE" => "Trade Republic (Depot)"}
    end

    test "an empty name brings the derived one back", %{conn: conn, scope: scope} do
      booking(scope, "Trade Republic Bank/Berlin", "Sparplan")
      {:ok, _} = Merchants.put_name(scope, "TRADE", "Mein Depot")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      assert render(element(view, "#merchant-TRADE")) =~ "Mein Depot"

      view |> element("#edit-name-TRADE") |> render_click()
      view |> form("#merchant-name-form-TRADE", %{"name" => ""}) |> render_submit()

      assert render(element(view, "#merchant-TRADE")) =~ "Trade Republic Bank"
      assert Merchants.list_names(scope) == %{}
    end
  end

  describe "Logos laden" do
    test "prefills the catalogue and reports what was blocked", %{conn: conn, scope: scope} do
      booking(scope, "EDEKA.KELS.0432/MUELHEIM", "Einkauf")

      {:ok, view, _html} = live(conn, ~p"/merchants")

      html = view |> element("#fetch-catalog-button") |> render_click()

      # The stub blocks the REWE host, standing in for bot protection.
      assert html =~ "Nicht abrufbar: REWE"
      assert render(element(view, "#merchant-EDEKA")) =~ "aus dem Katalog geladen"
      assert map_size(Merchants.list(scope)) == length(Catalog.keys()) - 1
    end

    test "leaves an uploaded logo alone", %{conn: conn, scope: scope} do
      booking(scope, "EDEKA.KELS.0432/MUELHEIM", "Einkauf")
      svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"></svg>|
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", svg, "image/svg+xml")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#fetch-catalog-button") |> render_click()

      assert Merchants.fetch_data(scope, "EDEKA").source == "upload"
      assert render(element(view, "#merchant-EDEKA")) =~ "eigener Upload"
    end
  end

  describe "upload" do
    test "stores a logo and shows it instead of the monogram", %{conn: conn, scope: scope} do
      booking(scope, "MALZERS.Backstube/Muelheim", "Brötchen")

      {:ok, view, _html} = live(conn, ~p"/merchants")

      # Monogram until a logo exists.
      assert render(element(view, "#merchant-MALZERS")) =~ "--merchant-hue"

      view |> element("#merchant-MALZERS button", "Logo hochladen") |> render_click()
      assert has_element?(view, "#upload-form")

      logo =
        file_input(view, "#upload-form", :logo, [
          %{name: "malzers.png", content: @png, type: "image/png"}
        ])

      assert render_upload(logo, "malzers.png") =~ "malzers.png"

      html = view |> element("#upload-form") |> render_submit()

      assert html =~ "Logo für „MALZERS“ gespeichert"
      assert Merchants.fetch_data(scope, "MALZERS").source == "upload"
      # Now an <img>, no longer a coloured monogram.
      assert render(element(view, "#merchant-MALZERS")) =~ "/merchants/MALZERS/icon"
    end

    test "refuses a file whose bytes aren't an image", %{conn: conn, scope: scope} do
      booking(scope, "MALZERS.Backstube/Muelheim", "Brötchen")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#merchant-MALZERS button", "Logo hochladen") |> render_click()

      logo =
        file_input(view, "#upload-form", :logo, [
          %{name: "fake.png", content: "<!DOCTYPE html><html></html>", type: "image/png"}
        ])

      render_upload(logo, "fake.png")
      html = view |> element("#upload-form") |> render_submit()

      assert html =~ "Die Datei ist kein Bild"
      assert Merchants.fetch_data(scope, "MALZERS") == nil
    end
  end

  describe "load from a website" do
    test "loads the site's logo and shows it", %{conn: conn, scope: scope} do
      booking(scope, "MALZERS.Backstube/Muelheim", "Brötchen")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#merchant-MALZERS button", "Logo hochladen") |> render_click()
      assert has_element?(view, "#logo-url-form")

      html = view |> form("#logo-url-form", url: "shop.example.test/linked") |> render_submit()

      assert html =~ "Logo für „MALZERS“ von cdn.example.test geladen"
      assert Merchants.fetch_data(scope, "MALZERS").source == "url"
      assert render(element(view, "#merchant-MALZERS")) =~ "von der Webseite geladen"
      refute has_element?(view, "#logo-url-form")
    end

    test "keeps the panel open and explains when no logo is found", %{conn: conn, scope: scope} do
      booking(scope, "MALZERS.Backstube/Muelheim", "Brötchen")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      view |> element("#merchant-MALZERS button", "Logo hochladen") |> render_click()

      html = view |> form("#logo-url-form", url: "missing.example.test") |> render_submit()

      assert html =~ "kein Logo gefunden"
      assert has_element?(view, "#logo-url-form")
      assert Merchants.fetch_data(scope, "MALZERS") == nil
    end
  end

  describe "delete" do
    test "brings the monogram back", %{conn: conn, scope: scope} do
      booking(scope, "MALZERS.Backstube/Muelheim", "Brötchen")
      {:ok, _} = Merchants.store_upload(scope, "MALZERS", @png, "image/png")

      {:ok, view, _html} = live(conn, ~p"/merchants")
      html = view |> element("#merchant-MALZERS button", "Entfernen") |> render_click()

      assert html =~ "es gilt wieder das Monogramm"
      assert Merchants.fetch_data(scope, "MALZERS") == nil
      assert render(element(view, "#merchant-MALZERS")) =~ "--merchant-hue"
    end
  end

  describe "the transaction list uses the stored logo" do
    test "shows an img for a merchant with a logo, a monogram otherwise", %{
      conn: conn,
      scope: scope
    } do
      booking(scope, "EDEKA.KELS.0432/MUELHEIM", "Einkauf")
      booking(scope, "ALDI.SUED/Muelheim.an.d", "Einkauf")
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")

      {:ok, _view, html} = live(conn, ~p"/transactions?all=1")

      assert html =~ "/merchants/EDEKA/icon"
      # Aldi has no logo, so it keeps its coloured tile.
      assert html =~ "--merchant-hue: #{FinanceWeb.MerchantIcon.hue("ALDI")}"
    end
  end
end
