defmodule Finance.Banking.FintsDirectoryTest do
  use ExUnit.Case, async: false

  alias Finance.Banking.FintsDirectory

  # config/test.exs points :fints_bankinfo at test/support/bankinfo/banks.data.

  test "lists banks with a FinTS PIN/TAN server, one per name and server" do
    assert [
             %{name: "Abtsgmünder Bank -Raiffeisen-", blz: "60069673", city: "Abtsgmünd"},
             %{name: "Commerzbank - GF comdirect", server: "https://fints.comdirect.de/fints"},
             %{name: "Sparkasse Hannover", city: "Hannover"}
           ] = FintsDirectory.banks()
  end

  test "uses the PIN/TAN server, not an RDH one" do
    assert FintsDirectory.find_by_blz("25050180").server ==
             "https://banking-ni4.s-fints-pt-ni.de/fints30"
  end

  test "resolves every bank code that has a FinTS server" do
    assert FintsDirectory.find_by_blz("60069674").name == "Abtsgmünder Bank -Raiffeisen-"
    assert FintsDirectory.find_by_blz("20041133").blz == "20041133"
  end

  test "ignores banks without a PIN/TAN server and unknown codes" do
    assert FintsDirectory.find_by_blz("12030000") == nil
    assert FintsDirectory.find_by_blz("10000000") == nil
    assert FintsDirectory.find_by_blz("99999999") == nil
    assert FintsDirectory.find_by_blz(nil) == nil
  end

  test "is empty when the bank info file is missing" do
    assert %{banks: [], by_blz: %{}} = FintsDirectory.parse("")
  end

  test "falls back to the shipped bank info without a configured path" do
    previous = Application.get_env(:finance, :fints_bankinfo)
    Application.delete_env(:finance, :fints_bankinfo)
    on_exit(fn -> Application.put_env(:finance, :fints_bankinfo, previous) end)

    assert %{server: "https://" <> _rest} = FintsDirectory.find_by_blz("20041111")
  end

  test "is empty when the configured file does not exist" do
    previous = Application.get_env(:finance, :fints_bankinfo)
    Application.put_env(:finance, :fints_bankinfo, "/nonexistent/banks.data")
    on_exit(fn -> Application.put_env(:finance, :fints_bankinfo, previous) end)

    assert FintsDirectory.banks() == []
  end
end
