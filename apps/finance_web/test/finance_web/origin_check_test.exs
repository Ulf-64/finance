defmodule FinanceWeb.OriginCheckTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias FinanceWeb.OriginCheck

  test "accepts the configured host" do
    assert OriginCheck.allowed?(URI.parse("https://finance.example.com"), "finance.example.com")
  end

  test "refuses another host and names the PHX_HOST that would fix it" do
    log =
      capture_log(fn ->
        refute OriginCheck.allowed?(URI.parse("http://192.168.1.20:4000"), "localhost")
      end)

    assert log =~ "PHX_HOST=localhost"
    assert log =~ "set PHX_HOST=192.168.1.20"
  end

  test "uses the endpoint's URL host by default" do
    assert OriginCheck.allowed?(URI.parse("http://localhost:4002"))
  end
end
