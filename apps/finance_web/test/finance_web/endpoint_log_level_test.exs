defmodule FinanceWeb.EndpointLogLevelTest do
  use ExUnit.Case, async: true

  import Plug.Test

  test "does not log GET requests to the root page" do
    assert FinanceWeb.Endpoint.log_level(conn(:get, "/")) == false
  end

  test "does not log successful MCP requests" do
    assert FinanceWeb.Endpoint.log_level(conn(:post, "/mcp")) == false
    assert FinanceWeb.Endpoint.log_level(%{conn(:post, "/mcp") | status: 200}) == false
    assert FinanceWeb.Endpoint.log_level(%{conn(:get, "/mcp/") | status: 202}) == false
  end

  test "logs failed MCP responses" do
    assert FinanceWeb.Endpoint.log_level(%{conn(:post, "/mcp") | status: 401}) == :info
    assert FinanceWeb.Endpoint.log_level(%{conn(:post, "/mcp") | status: 500}) == :info
  end

  test "logs all other requests at info level" do
    assert FinanceWeb.Endpoint.log_level(conn(:get, "/payments")) == :info
    assert FinanceWeb.Endpoint.log_level(conn(:post, "/")) == :info
  end
end
