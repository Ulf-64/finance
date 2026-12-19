defmodule FinanceWeb.EndpointLogLevelTest do
  use ExUnit.Case, async: true

  import Plug.Test

  test "does not log GET requests to the root page" do
    assert FinanceWeb.Endpoint.log_level(conn(:get, "/")) == false
  end

  test "logs all other requests at info level" do
    assert FinanceWeb.Endpoint.log_level(conn(:get, "/payments")) == :info
    assert FinanceWeb.Endpoint.log_level(conn(:post, "/")) == :info
  end
end
