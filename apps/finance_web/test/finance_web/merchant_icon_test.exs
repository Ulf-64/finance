defmodule FinanceWeb.MerchantIconTest do
  @moduledoc """
  The payee strings here are verbatim from real DKB exports. That's the whole
  point: the tile is only useful if the same shop always looks the same, and
  the same shop never spells itself the same way twice.
  """
  use ExUnit.Case, async: true

  alias FinanceWeb.MerchantIcon

  defp key(payee, amount \\ "-10.00") do
    MerchantIcon.key(%{payee: payee, payer: "ISSUER", amount: Decimal.new(amount)})
  end

  describe "an assigned merchant" do
    test "replaces the counterparty in key and name" do
      booking = %{
        payee: "Musterbank AG",
        payer: nil,
        merchant: "Bäckerei Korn",
        amount: Decimal.new("-3.20")
      }

      assert MerchantIcon.key(booking) == "BÄCKEREI"
      assert MerchantIcon.counterparty_name(booking) == "Bäckerei Korn"
    end

    test "is ignored when blank" do
      booking = %{payee: "Musterbank AG", payer: nil, merchant: nil, amount: Decimal.new("-3.20")}
      assert MerchantIcon.key(booking) == "MUSTERBANK"
    end
  end

  describe "key/1 collapses text variants of one merchant" do
    test "Edeka, across four spellings and two store codes" do
      assert key("EDEKA.KELS.0432/MUELHEIM") == "EDEKA"
      assert key("EDEKA.WIESCHER.WEG/MUELHEIM") == "EDEKA"
      # `EDK` is Edeka's own booking abbreviation — resolved via @aliases, so
      # both Paschmann variants land on the same tile as the rest.
      assert key("EDK.EDEKA.PASCHMANN/MUELHEIM.AN.D") == "EDEKA"
      assert key("EDK.LMM.PASCHMANN/MUELHEIM.RUHR") == "EDEKA"
    end

    test "Amazon, in both of its booking spellings" do
      assert key("Amazon.de.NH42J0KB4/AMAZON.DE") == "AMAZON"
      assert key("AMZN.Mktp.DE.NA7337S24/AMZN.COM.BILL") == "AMAZON"
    end

    test "Aldi, with and without the legal form" do
      assert key("ALDI SE U. CO. KG/ESSENER STR. 46/48/MUELHEIM AN DER RU/DE") == "ALDI"
      assert key("ALDI.SUED/Muelheim.an.d") == "ALDI"
    end

    test "retailers that append a marketing tail" do
      assert key("Lidl.sagt.Danke/Muelheim.an.d") == "LIDL"
      assert key("REWE SAGT DANKE. 58659240/Essener St/Muelheim an der Ru /DE") == "REWE"
      assert key("JAWOLL.SAGT.DANKE/MUELHEIM") == "JAWOLL"
      assert key("DM.DROGERIE.SAGT.DANKE/Muelheim.an.d") == "DM"
    end

    test "store numbers never split a merchant in two" do
      assert key("Rossmann.3821/Muelheim") == "ROSSMANN"
      assert key("ROSSMANN 1137 MUELHEIM") == "ROSSMANN"
      assert key("KAUFLAND.MUELHEIM.4983/MUELHEIM.AN.D") == "KAUFLAND"
      assert key("SHELL.1083/DUISBURG") == "SHELL"
    end

    test "legal forms are dropped" do
      assert key("Telekom Deutschland GmbH") == "TELEKOM"
      assert key("MESSE ESSEN GMBH") == "MESSE"
      assert key("DOEBBE BAECK. GMBHUCO KG 113 GIR 79939920") == "DOEBBE"
      assert key("HORSTHEMKE BACKBETRIEBE Fil. 028 GIR 69247364") == "HORSTHEMKE"
    end

    test "a leading initial is not the merchant" do
      assert key("H.CZAIKOWSKI.GETRAENKE/MUELHEIM") == "CZAIKOWSKI"
    end

    test "a leading article is not the merchant either" do
      # Found by looking at the real list: all three used to collapse to "DIE",
      # so a vet, a dermatologist and a hairdresser shared one tile.
      assert key("Die Tierarztpraxis") == "TIERARZTPRAXIS"
      assert key("DIE HAUTAERZTE, ESSEN") == "HAUTAERZTE"
      assert key("Die.Schoenmacherei...L/Muelheim") == "SCHOENMACHEREI"
    end

    test "card reference codes are dropped" do
      assert key("Amazon.de.NH42J0KB4/AMAZON.DE") == "AMAZON"
      assert key("FREENOW..DJR1GZ.2/FREE.NOW.COM.") == "FREENOW"
      assert key("STAR..Mulheim/Mulheim") == "STAR"
    end

    test "everything after the address separator is location, not identity" do
      assert key("MALZERS.Backstube/Muelheim") == "MALZERS"
      assert key("Scholand.Einzelhan/Muelheim.an.d") == "SCHOLAND"
      assert key("SPK.MUELHEIM.AN.DER.RUH/HEISSEN") == "SPK"
    end
  end

  describe "key/1 direction" do
    test "an expense is named after the payee" do
      tx = %{payee: "EDEKA", payer: "Max Mustermann", amount: Decimal.new("-20.00")}
      assert MerchantIcon.key(tx) == "EDEKA"
    end

    test "income is named after the payer" do
      tx = %{payee: "Max Mustermann", payer: "Arbeitgeber AG", amount: Decimal.new("2500.00")}
      assert MerchantIcon.key(tx) == "ARBEITGEBER"
    end

    test "falls back to the other side when one is blank" do
      tx = %{payee: "", payer: "EDEKA", amount: Decimal.new("-20.00")}
      assert MerchantIcon.key(tx) == "EDEKA"
    end
  end

  describe "key/1 gives up rather than inventing a name" do
    test "on placeholder counterparties" do
      assert key("NOTPROVIDED") == nil
      assert key("ISSUER") == nil
    end

    test "on text with nothing identity-bearing left" do
      assert key("1234 5678") == nil
      assert key("") == nil
      assert MerchantIcon.key(%{payee: nil, payer: nil, amount: Decimal.new("-1")}) == nil
    end
  end

  describe "initials/1 and hue/1" do
    test "two letters, upper case" do
      assert MerchantIcon.initials("EDEKA") == "ED"
      assert MerchantIcon.initials("DM") == "DM"
    end

    test "the same merchant always gets the same hue" do
      assert MerchantIcon.hue("EDEKA") == MerchantIcon.hue("EDEKA")
      assert MerchantIcon.hue("EDEKA") in 0..359
    end

    test "different merchants generally differ" do
      hues = Enum.map(~w(EDEKA ALDI LIDL REWE ROSSMANN AMAZON TELEKOM SHELL), &MerchantIcon.hue/1)

      # Collisions are possible with a 360-slot hash; a wholesale collapse is not.
      assert length(Enum.uniq(hues)) >= 7
    end
  end

  describe "fallback_icon/1" do
    test "maps known categories" do
      assert MerchantIcon.fallback_icon("Lebensmittel") == "hero-shopping-cart-mini"
      assert MerchantIcon.fallback_icon("Umbuchung") == "hero-arrows-right-left-mini"
    end

    test "has a symbol for unknown and missing categories" do
      assert MerchantIcon.fallback_icon("Gibt es nicht") == "hero-question-mark-circle-mini"
      assert MerchantIcon.fallback_icon(nil) == "hero-question-mark-circle-mini"
    end
  end
end
