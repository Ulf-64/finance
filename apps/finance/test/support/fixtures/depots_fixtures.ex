defmodule Finance.DepotsFixtures do
  @moduledoc """
  Test helpers for creating depots and holdings via the `Finance.Depots` context.
  """

  alias Finance.Depots

  def depot_fixture(scope, attrs \\ %{}) do
    {:ok, depot} =
      Depots.create_depot(scope, Enum.into(attrs, %{name: "Test Depot"}))

    depot
  end

  def holding_fixture(depot, attrs \\ %{}) do
    {:ok, holding} =
      Depots.create_holding(
        depot,
        Enum.into(attrs, %{
          name: "SAP SE",
          type: "Aktie",
          symbol: "SAP.DE",
          quantity: "10",
          currency: "EUR"
        })
      )

    holding
  end
end
