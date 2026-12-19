defmodule Finance.Depots.TradeRepublicDumpTest do
  use ExUnit.Case, async: true

  alias Finance.Depots.TradeRepublicDump

  describe "redact/1" do
    test "masks IBANs and long digit runs in nested payloads" do
      payload = %{
        "a" => ["IBAN DE89370400440532013000", "DE89 3704 0044 0532 0130 00"],
        "b" => %{"text" => "Depot 1234567890", "amount" => 12.5},
        "c" => "10 Stk. à 123,45 € am 01.12.2026"
      }

      assert TradeRepublicDump.redact(payload) == %{
               "a" => ["IBAN <IBAN>", "<IBAN>"],
               "b" => %{"text" => "Depot <NUMBER>", "amount" => 12.5},
               "c" => "10 Stk. à 123,45 € am 01.12.2026"
             }
    end
  end

  describe "sample/1" do
    test "takes up to three events per type and skips canceled ones" do
      events =
        for i <- 1..5, do: %{"id" => "buy-#{i}", "eventType" => "ORDER_EXECUTED"}

      events =
        events ++
          [
            %{"id" => "canceled", "eventType" => "CREDIT", "status" => "canceled"},
            %{"id" => "credit", "eventType" => "CREDIT"}
          ]

      ids = events |> TradeRepublicDump.sample() |> Enum.map(& &1["id"]) |> Enum.sort()

      assert ids == ["buy-1", "buy-2", "buy-3", "credit"]
    end
  end
end
