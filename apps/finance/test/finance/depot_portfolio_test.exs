defmodule Finance.DepotPortfolioTest do
  use Finance.DataCase, async: false

  import Finance.DepotsFixtures

  alias Finance.DepotValueSnapshot
  alias Finance.Depots
  alias Finance.Repo

  test "records one snapshot per day and updates it", %{scope: scope} do
    depot = depot_fixture(scope)

    holding =
      holding_fixture(depot, %{
        name: "SAP",
        quantity: "10",
        current_price: "100",
        currency: "EUR"
      })

    today = Date.utc_today()

    assert [snapshot] =
             Repo.all(from(s in DepotValueSnapshot, where: s.depot_id == ^depot.id))

    assert snapshot.date == today
    assert Decimal.equal?(snapshot.value_eur, Decimal.new("1000.00"))

    assert {:ok, _} = Depots.update_holding(holding, %{current_price: "120"})
    Depots.record_all_snapshots(scope)

    assert [snapshot] =
             Repo.all(from(s in DepotValueSnapshot, where: s.depot_id == ^depot.id))

    assert Decimal.equal?(snapshot.value_eur, Decimal.new("1200.00"))
  end

  test "carries snapshots forward and totals per date", %{scope: scope} do
    depot = depot_fixture(scope)

    holding_fixture(depot, %{
      name: "SAP",
      quantity: "10",
      current_price: "100",
      currency: "EUR"
    })

    today = Date.utc_today()

    for {days_ago, value} <- [{2, "800"}, {1, "900"}] do
      %DepotValueSnapshot{depot_id: depot.id}
      |> DepotValueSnapshot.changeset(%{
        date: Date.add(today, -days_ago),
        value_eur: Decimal.new(value)
      })
      |> Repo.insert!()
    end

    history = Depots.portfolio_history(scope, Date.add(today, -2), today)

    assert Decimal.equal?(history.first_total, Decimal.new("800"))
    assert Decimal.equal?(history.latest_total, Decimal.new("1000"))
    assert Decimal.equal?(history.change, Decimal.new("200"))
    assert Decimal.equal?(history.change_pct, Decimal.new("25.0"))

    totals =
      history.series
      |> Enum.filter(&(&1["depot"] == "Gesamt"))
      |> Enum.map(& &1["value"])

    assert totals == [800.0, 900.0, 1000.0]
  end

  test "returns an empty history without depots", %{scope: scope} do
    history = Depots.portfolio_history(scope, Date.utc_today(), Date.utc_today())

    assert history.series == []
    assert Decimal.equal?(history.latest_total, Decimal.new(0))
  end
end
