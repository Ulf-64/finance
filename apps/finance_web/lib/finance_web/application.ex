defmodule FinanceWeb.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      FinanceWeb.Telemetry,
      FinanceWeb.LoginThrottle,
      # Started explicitly: Anubis skips HTTP servers when endpoints do not serve (tests).
      {FinanceWeb.MCP.Server, transport: {:streamable_http, start: true}},
      # Start a worker by calling: FinanceWeb.Worker.start_link(arg)
      # {FinanceWeb.Worker, arg},
      # Start to serve requests, typically the last entry
      FinanceWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: FinanceWeb.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    FinanceWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
