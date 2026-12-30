defmodule FinanceWeb.MCP.Tools.NetWorth do
  @moduledoc """
  Net worth in EUR today and at every month end since the first booking:
  open accounts plus depots. Other currencies use today's rate; depot values
  exist only from `depots_since` on.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "net_worth",
    annotations: %{readOnlyHint: true}

  alias Finance.NetWorth
  alias FinanceWeb.MCP.Helpers

  schema do
  end

  @impl true
  def execute(_params, frame) do
    history = frame |> Helpers.scope() |> NetWorth.history()

    %{
      current: List.last(history.points),
      month_end: history.points,
      depots_since: history.depots_since,
      converted_at_todays_rate: history.converted_currencies,
      missing_currencies: history.missing_currencies
    }
    |> Helpers.reply(frame)
  end
end
