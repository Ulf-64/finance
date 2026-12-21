defmodule Finance.DemoTest do
  use Finance.DataCase, async: false

  alias Finance.Accounts.User
  alias Finance.Demo

  @email "demo-test@finance.local"

  # The demo rules and budgets refer to the default categories, which tests
  # normally skip at registration.
  setup do
    Application.put_env(:finance, :seed_default_labels, true)
    on_exit(fn -> Application.put_env(:finance, :seed_default_labels, false) end)
  end

  test "seed! creates the demo user with accounts, bookings and a depot" do
    summary = Demo.seed!(email: @email, months: 3)

    assert summary.email == @email
    assert summary.bookings > 0
    assert summary.holdings > 0

    user = Repo.get_by!(User, email: @email)
    assert Repo.aggregate(from(a in Finance.Account, where: a.user_id == ^user.id), :count) == 2
  end

  test "seed! refuses an existing demo user unless reset is given" do
    Demo.seed!(email: @email, months: 3)

    assert_raise ArgumentError, fn -> Demo.seed!(email: @email, months: 3) end

    Demo.seed!(email: @email, months: 3, reset: true)
    assert Repo.aggregate(from(u in User, where: u.email == ^@email), :count) == 1
  end

  test "the depot history rises into today's value without a jump" do
    Demo.seed!(email: @email, months: 12)

    user = Repo.get_by!(User, email: @email)

    values =
      Repo.all(
        from(s in Finance.DepotValueSnapshot,
          join: d in assoc(s, :depot),
          where: d.user_id == ^user.id,
          order_by: s.date,
          select: s.value_eur
        )
      )

    today = List.last(values)
    last_month = Enum.at(values, -2)

    # Monthly growth of 0.9 % plus at most 1.5 % noise: the newest monthly
    # point stays within a few percent of today's value.
    ratio = last_month |> Decimal.div(today) |> Decimal.to_float()
    assert ratio > 0.97 and ratio < 1.01
    assert Decimal.compare(hd(values), today) == :lt
  end

  test "the offline source never reaches the network" do
    assert Demo.Offline.fetch("IWDA.AS") == {:error, :demo_mode}
    assert Demo.Offline.fetch("https://example.com/favicon.ico") == {:error, :demo_mode}
  end
end
