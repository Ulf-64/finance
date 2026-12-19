defmodule FinTS.QuirksTest do
  use ExUnit.Case, async: true

  alias FinTS.Quirks

  describe "bic/2" do
    test "knows the built-in banks" do
      assert Quirks.bic("20041111") == "COBADEHDXXX"
      assert Quirks.bic("12030000") == "BYLADEM1001"
    end

    test "prefers the caller's map and falls back to the built-in table" do
      bics = %{"20041111" => "OVERRIDE", "50010517" => "INGDDEFFXXX"}

      assert Quirks.bic("20041111", bics) == "OVERRIDE"
      assert Quirks.bic("50010517", bics) == "INGDDEFFXXX"
      assert Quirks.bic("12030000", bics) == "BYLADEM1001"
    end

    test "returns nil for an unknown bank" do
      assert Quirks.bic("99999999") == nil
      assert Quirks.bic(nil, %{}) == nil
    end
  end

  describe "clean_text/1" do
    test "turns the DKB 0x13 into a dash and other control characters into spaces" do
      assert Quirks.clean_text("Dialog abgebrochen \x13 Produkt") ==
               "Dialog abgebrochen - Produkt"

      assert Quirks.clean_text("Zeile\neins\x7F") == "Zeile eins "
    end

    test "passes nil through" do
      assert Quirks.clean_text(nil) == nil
    end
  end
end
