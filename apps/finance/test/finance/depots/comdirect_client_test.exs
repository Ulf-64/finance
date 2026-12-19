defmodule Finance.Depots.ComdirectClientTest do
  use ExUnit.Case, async: true

  alias Finance.Depots.ComdirectClient

  describe "request_info/1" do
    test "builds the x-http-request-info JSON with a stable sessionId and a 9-digit requestId" do
      json = ComdirectClient.request_info("session-uuid-123")

      assert {:ok, decoded} = Jason.decode(json)
      assert decoded["clientRequestId"]["sessionId"] == "session-uuid-123"

      request_id = decoded["clientRequestId"]["requestId"]
      assert request_id =~ ~r/^\d{9}$/
    end
  end
end
