defmodule FinanceWeb.MCPAuth do
  @moduledoc """
  Authenticates `/mcp` requests with a personal MCP token
  (`Authorization: Bearer <token>`) and assigns `current_scope` and
  `mcp_write?` (whether the token may use the tools that change data).
  Requests without a valid token are rejected with 401.
  """

  import Plug.Conn

  alias Finance.Accounts
  alias Finance.Accounts.Scope

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, user, write?} <- Accounts.verify_mcp_token(String.trim(token)) do
      conn
      |> assign(:current_scope, Scope.for_user(user))
      |> assign(:mcp_write?, write?)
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
