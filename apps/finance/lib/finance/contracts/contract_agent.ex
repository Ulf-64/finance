defmodule Finance.Contracts.ContractAgent do
  @moduledoc """
  Jido agent that runs `Finance.Contracts.Actions.AnalyzeContracts` in the
  background when triggered via the `analyze_contracts` signal.
  """

  use Jido.Agent,
    name: "contracts",
    schema: [],
    signal_routes: [
      {"analyze_contracts", Finance.Contracts.Actions.AnalyzeContracts}
    ]

  @id "contracts"

  def id, do: @id
end
