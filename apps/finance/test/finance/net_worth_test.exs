defmodule Finance.NetWorthTest do
  use Finance.DataCase, async: false

  import Finance.DepotsFixtures
  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.DepotValueSnapshot
  alias Finance.NetWorth
  alias Finance.Repo

  @today ~D[2026-03-15]

  defp account(scope, attrs) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{name: "Giro", balance: "1000", balance_date: @today})
      )

    account
  end

  defp booking(scope, account, date, amount) do
    transaction_fixture(scope, %{account_id: account.id, booking_date: date, amount: amount})
  end

  defp snapshot(depot, date, value) do
    %DepotValueSnapshot{depot_id: depot.id}
    |> DepotValueSnapshot.changeset(%{date: date, value_eur: Decimal.new(value)})
    |> Repo.insert!()
  end

  defp totals(history), do: Enum.map(history.points, &{&1.date, Decimal.to_string(&1.total)})

  test "month-end points from the first booking, anchored at today's balance", %{scope: scope} do
    giro = account(scope, %{})
    booking(scope, giro, ~D[2026-01-05], "-50.00")
    booking(scope, giro, ~D[2026-02-10], "200.00")

    history = NetWorth.history(scope, today: @today)

    assert totals(history) == [
             {~D[2026-01-31], "800.00"},
             {~D[2026-02-28], "1000.00"},
             {@today, "1000.00"}
           ]

    assert history.depots_since == nil
  end

  test "depots count from their first snapshot, carried forward", %{scope: scope} do
    giro = account(scope, %{})
    booking(scope, giro, ~D[2026-01-05], "-50.00")
    depot = depot_fixture(scope)
    # A later snapshot must not leak into an earlier month end.
    snapshot(depot, ~D[2026-02-20], "500")
    snapshot(depot, ~D[2026-03-10], "650")

    history = NetWorth.history(scope, today: @today)

    assert Enum.map(history.points, &Decimal.to_string(&1.depots)) == ["0", "500", "650"]
    assert List.last(history.points).total |> Decimal.equal?(Decimal.new("1650"))
    assert history.depots_since == ~D[2026-02-20]
  end

  test "closed accounts are left out, like in the dashboard total", %{scope: scope} do
    giro = account(scope, %{})
    booking(scope, giro, ~D[2026-03-01], "-10.00")
    account(scope, %{name: "Alt", balance: "300", closed: true})

    assert [{@today, "1000.00"}] = totals(NetWorth.history(scope, today: @today))
  end

  test "other currencies use today's rate; a currency without a rate drops out",
       %{scope: scope} do
    giro = account(scope, %{})
    booking(scope, giro, ~D[2026-03-01], "-10.00")
    account(scope, %{name: "USD", balance: "100", currency: "USD"})
    account(scope, %{name: "THB", balance: "5000", currency: "THB"})

    rate = fn
      "USD" -> {:ok, Decimal.new("0.9")}
      _other -> {:error, :not_found}
    end

    history = NetWorth.history(scope, today: @today, rate: rate)

    assert [{@today, "1090.00"}] = totals(history)
    assert history.converted_currencies == ["USD"]
    assert history.missing_currencies == ["THB"]
  end

  test "without bookings or snapshots there is no series", %{scope: scope} do
    account(scope, %{})

    assert %{points: [], depots_since: nil} = NetWorth.history(scope, today: @today)
  end

  test "another user's accounts and depots don't count", %{scope: scope} do
    giro = account(scope, %{})
    booking(scope, giro, ~D[2026-03-01], "-10.00")

    other = Finance.AccountsFixtures.user_scope_fixture()
    other_giro = account(other, %{balance: "99999"})
    booking(other, other_giro, ~D[2026-03-01], "-10.00")
    snapshot(depot_fixture(other), ~D[2026-03-01], "77777")

    assert [{@today, "1000.00"}] = totals(NetWorth.history(scope, today: @today))
  end
end
