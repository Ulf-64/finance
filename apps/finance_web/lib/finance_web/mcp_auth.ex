defmodule FinanceWeb.MCPAuth do
  @moduledoc """
  Authenticates `/mcp` requests with a personal MCP token
  (`Authorization: Bearer <token>`) and assigns `current_scope`. Requests
  without a valid token are rejected with 401.
  """

  import Plug.Conn

  alias Finance.Accounts
  alias Finance.Accounts.Scope

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         %Accounts.User{} = user <- Accounts.get_user_by_mcp_token(String.trim(token)) do
      assign(conn, :current_scope, Scope.for_user(user))
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="finance"))
        |> put_resp_content_type("application/json")
        |> send_resp(401, ~s({"error":"invalid or missing MCP token"}))
        |> halt()
    end
  end
end
