defmodule Finance.MerchantsTest do
  use Finance.DataCase, async: false

  alias Finance.Merchants
  alias Finance.Merchants.Catalog
  alias Finance.Merchants.Icon
  alias Finance.Merchants.IconSourceStub

  @png IconSourceStub.png()
  @html "<!DOCTYPE html><html><body>nope</body></html>"

  describe "validate_image/2 refuses what a header-only check would let through" do
    test "accepts a real PNG" do
      assert Merchants.validate_image(@png, "image/png") == :ok
    end

    test "refuses an HTML page that admits it is one" do
      # Rossmann's actual behaviour: 200 plus a bot-protection page.
      assert Merchants.validate_image(@html, "text/html") ==
               {:error, {:unsupported_type, "text/html"}}
    end

    test "refuses HTML dressed up as a PNG" do
      # A lying content-type is only caught by looking at the bytes.
      assert Merchants.validate_image(@html, "image/png") == {:error, :not_an_image}
    end

    test "accepts an ICO" do
      ico = <<0x00, 0x00, 0x01, 0x00, 0x02, 0x00, 0x00::size(80)>>
      assert Merchants.validate_image(ico, "image/x-icon") == :ok
    end

    test "accepts an SVG" do
      svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"></svg>|
      assert Merchants.validate_image(svg, "image/svg+xml") == :ok
    end

    test "refuses empty and oversized payloads" do
      assert Merchants.validate_image("", "image/png") == {:error, :empty}

      too_big = @png <> :binary.copy("x", Icon.max_bytes())
      assert {:error, {:too_large, _}} = Merchants.validate_image(too_big, "image/png")
    end
  end

  describe "store_upload/4" do
    test "stores and can be read back", %{scope: scope} do
      assert {:ok, icon} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")

      assert icon.source == "upload"
      assert icon.byte_size == byte_size(@png)

      stored = Merchants.fetch_data(scope, "EDEKA")
      assert stored.data == @png
      assert stored.content_type == "image/png"
    end

    test "replaces an earlier icon for the same merchant", %{scope: scope} do
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")
      svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"></svg>|
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", svg, "image/svg+xml")

      assert Merchants.fetch_data(scope, "EDEKA").content_type == "image/svg+xml"
      assert map_size(Merchants.list(scope)) == 1
    end

    test "rejects a file whose bytes aren't an image", %{scope: scope} do
      assert {:error, :not_an_image} =
               Merchants.store_upload(scope, "EDEKA", @html, "image/png")

      assert Merchants.list(scope) == %{}
    end
  end

  describe "delete/2" do
    test "brings back the generated monogram by removing the icon", %{scope: scope} do
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")
      assert :ok = Merchants.delete(scope, "EDEKA")
      assert Merchants.fetch_data(scope, "EDEKA") == nil
    end
  end

  describe "fetch_catalog/1" do
    test "stores one icon per reachable catalogue entry", %{scope: scope} do
      # The stub blocks the REWE host, standing in for bot protection.
      expected = length(Catalog.keys()) - 1

      assert %{stored: ^expected, skipped: 0, errors: errors} = Merchants.fetch_catalog(scope)

      icons = Merchants.list(scope)
      assert map_size(icons) == expected
      assert Enum.all?(Map.values(icons), &(&1.source == "fetch"))
      assert Map.has_key?(icons, "EDEKA")

      # A blocked site is reported, not stored — and doesn't abort the run.
      assert errors == [{"REWE", {:unsupported_type, "text/html"}}]
      refute Map.has_key?(icons, "REWE")
    end

    test "never overwrites an upload", %{scope: scope} do
      svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"></svg>|
      {:ok, _} = Merchants.store_upload(scope, "EDEKA", svg, "image/svg+xml")

      assert %{skipped: 1} = Merchants.fetch_catalog(scope)

      # Still the hand-picked file, not a 32px favicon.
      kept = Merchants.fetch_data(scope, "EDEKA")
      assert kept.source == "upload"
      assert kept.content_type == "image/svg+xml"
    end

    test "refreshes a previously fetched icon", %{scope: scope} do
      assert %{stored: n} = Merchants.fetch_catalog(scope)
      assert %{stored: ^n, skipped: 0} = Merchants.fetch_catalog(scope)
      assert map_size(Merchants.list(scope)) == n
    end
  end

  describe "fetch_from_url/3" do
    test "stores a URL that is an image itself", %{scope: scope} do
      assert {:ok, "https://example.test/logo.png"} =
               Merchants.fetch_from_url(scope, "EDEKA", " example.test/logo.png ")

      icon = Merchants.fetch_data(scope, "EDEKA")
      assert icon.source == "url"
      assert icon.source_url == "https://example.test/logo.png"
      assert icon.data == @png
    end

    test "prefers the page's apple-touch icon over its other icons", %{scope: scope} do
      assert {:ok, "https://cdn.example.test/touch.png"} =
               Merchants.fetch_from_url(scope, "EDEKA", "https://shop.example.test/linked")
    end

    test "falls back to the site's well-known icon paths", %{scope: scope} do
      # The stub answers this page with bot-protection HTML and no <link> tags.
      assert {:ok, "https://shop.example.test/apple-touch-icon.png"} =
               Merchants.fetch_from_url(scope, "EDEKA", "https://shop.example.test/html")
    end

    test "reports when no candidate is an image", %{scope: scope} do
      assert {:error, :no_icon} =
               Merchants.fetch_from_url(scope, "EDEKA", "https://missing.example.test")

      assert Merchants.fetch_data(scope, "EDEKA") == nil
    end

    test "refuses URLs that are not http(s)", %{scope: scope} do
      assert {:error, :invalid_url} = Merchants.fetch_from_url(scope, "EDEKA", "ftp://x.test")
      assert {:error, :invalid_url} = Merchants.fetch_from_url(scope, "EDEKA", "  ")
    end

    test "is kept when the catalogue is fetched again", %{scope: scope} do
      {:ok, _} = Merchants.fetch_from_url(scope, "EDEKA", "https://example.test/logo.png")

      assert %{skipped: 1} = Merchants.fetch_catalog(scope)
      assert Merchants.fetch_data(scope, "EDEKA").source == "url"
    end
  end

  describe "user isolation" do
    test "icons are per user", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()

      {:ok, _} = Merchants.store_upload(scope, "EDEKA", @png, "image/png")

      assert Merchants.fetch_data(other, "EDEKA") == nil
      assert Merchants.list(other) == %{}
    end
  end

  describe "put_name/3 and list_names/1" do
    test "saves, replaces and clears a display name", %{scope: scope} do
      assert {:ok, _} = Merchants.put_name(scope, "TRADE", "  Trade Republic Bank GmbH  ")
      assert Merchants.list_names(scope) == %{"TRADE" => "Trade Republic Bank GmbH"}

      assert {:ok, _} = Merchants.put_name(scope, "TRADE", "Trade Republic")
      assert Merchants.list_names(scope) == %{"TRADE" => "Trade Republic"}

      # A blank name falls back to the derived one.
      assert {:ok, nil} = Merchants.put_name(scope, "TRADE", " ")
      assert Merchants.list_names(scope) == %{}
    end

    test "names are private to their user", %{scope: scope} do
      {:ok, _} = Merchants.put_name(scope, "EDEKA", "Edeka Kels")
      other = Finance.Accounts.Scope.for_user(Finance.AccountsFixtures.user_fixture())

      assert Merchants.list_names(other) == %{}
    end

    test "rejects names over 140 characters", %{scope: scope} do
      assert {:error, changeset} = Merchants.put_name(scope, "EDEKA", String.duplicate("x", 141))
      assert %{name: [_]} = errors_on(changeset)
    end
  end
end
