defmodule FinanceWeb.OriginCheck do
  @moduledoc """
  Socket origin check for production. It accepts the same origins as Phoenix's
  default (`check_origin: true`): the host must equal the endpoint's URL host,
  which comes from `PHX_HOST`. A refused origin additionally logs which
  `PHX_HOST` would fix it, because a wrong host otherwise only shows up as a
  LiveView that never connects.
  """

  require Logger

  @doc "Called by Phoenix with the parsed `Origin` header of a socket request."
  def allowed?(%URI{host: host}, expected \\ configured_host()) do
    if host == expected do
      true
    else
      Logger.warning(
        "Refused a connection from #{inspect(host)}: the app expects PHX_HOST=#{expected}. " <>
          "If you open the app under #{host}, set PHX_HOST=#{host} and restart it."
      )

      false
    end
  end

  defp configured_host, do: FinanceWeb.Endpoint.config(:url)[:host]
end
