defmodule Finance.LiquidityTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Contracts
  alias Finance.Liquidity
  alias Finance.StandingOrders

  @today ~D[2026-07-10]

  defp account_fixture(scope, attrs) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{
          "name" => "Giro",
          "iban" => "DE02120300000000202051"
        })
      )

    account
  end

  # Three monthly bookings with a stable amount — the minimum the detector
  # needs to call something a monthly subscription.
  defp monthly_series(scope, payee, amount, dates) do
    for date <- dates do
      transaction_fixture(scope, %{
        booking_date: date,
        payee: payee,
        amount: amount,
        purpose: "#{payee} #{date}"
      })
    end
  end

  defp contract_with(scope, name, transactions) do
    {:ok, contract} = Contracts.create_contract(scope, %{"name" => name})

    contract =
      Enum.reduce(transactions, contract, fn tx, acc ->
        {:ok, updated} = Contracts.add_transaction(scope, acc, tx.id)
        updated
      end)

    contract
  end

  defp standing_order(scope, attrs) do
    account =
      account_fixture(scope, %{
        "name" => "Dauerauftragskonto",
        "iban" => "DE12500105170648489890"
      })

    {:ok, order} =
      StandingOrders.create(
        scope,
        Enum.into(attrs, %{
          "account_id" => account.id,
          "creditor_name" => "Vermieter",
          "creditor_iban" => "DE89370400440532002400",
          "amount" => "900",
          "interval" => "monthly",
          "next_due_on" => ~D[2026-07-20]
        })
      )

    order
  end

  defp groceries(scope) do
    for {date, payee, amount} <- [
          {~D[2026-04-10], "Supermarkt A", "-300.00"},
          {~D[2026-05-10], "Supermarkt B", "-400.00"},
          {~D[2026-06-10], "Supermarkt C", "-500.00"}
        ] do
      transaction_fixture(scope, %{
        booking_date: date,
        payee: payee,
        amount: amount,
        purpose: "Einkauf #{payee}"
      })
    end
  end

  test "offers 30, 60, 90 and 365 days" do
    assert Liquidity.horizon_options() == [30, 60, 90, 365]
  end

  describe "opening_balance/1" do
    test "is zero without accounts", %{scope: scope} do
      assert Decimal.equal?(Liquidity.opening_balance(scope), Decimal.new(0))
    end

    test "sums the current balance across accounts", %{scope: scope} do
      account_fixture(scope, %{
        "name" => "Giro",
        "iban" => "DE02120300000000202051",
        "balance" => "1000",
        "balance_date" => "2026-06-30"
      })

      account_fixture(scope, %{
        "name" => "Tagesgeld",
        "iban" => "DE12500105170648489890",
        "balance" => "5000",
        "balance_date" => "2026-06-30"
      })

      assert Decimal.equal?(Liquidity.opening_balance(scope), Decimal.new("6000"))
    end

    test "carries bookings after the balance date into the opening balance", %{scope: scope} do
      account =
        account_fixture(scope, %{
          "balance" => "1000",
          "balance_date" => "2026-06-30"
        })

      transaction_fixture(scope, %{
        booking_date: ~D[2026-07-02],
        amount: "-250.00",
        account_id: account.id
      })

      assert Decimal.equal?(Liquidity.opening_balance(scope), Decimal.new("750.00"))
    end

    test "excludes closed accounts", %{scope: scope} do
      account_fixture(scope, %{
        "name" => "Offen",
        "balance" => "100"
      })

      account_fixture(scope, %{
        "name" => "Alt",
        "iban" => "DE12500105170648489890",
        "balance" => "50",
        "closed" => true
      })

      assert Decimal.equal?(Liquidity.opening_balance(scope), Decimal.new("100"))
    end
  end

  describe "recurring_items/1" do
    test "is empty without any recurring data", %{scope: scope} do
      assert Liquidity.recurring_items(scope) == []
    end

    test "turns a detected subscription into an item", %{scope: scope} do
      monthly_series(scope, "Netflix", "-17.99", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      assert [item] = Liquidity.recurring_items(scope)
      assert item.label == "Netflix"
      assert item.cadence == :monthly
      assert item.source == :subscription
      assert Decimal.equal?(item.amount, Decimal.new("-17.99"))
      # The detector projects in days (median interval), not calendar months.
      assert item.next_due == ~D[2026-07-06]
    end

    test "a contract replaces the detected series for the same counterparty",
         %{scope: scope} do
      transactions =
        monthly_series(scope, "Allianz", "-88.00", [
          ~D[2026-04-10],
          ~D[2026-05-10],
          ~D[2026-06-10]
        ])

      contract = contract_with(scope, "Hausrat", transactions)
      {:ok, _} = Contracts.analyze(scope, contract)

      assert [item] = Liquidity.recurring_items(scope)
      assert item.source == :contract
      assert item.label == "Hausrat"
      assert item.cadence == :monthly
      assert Decimal.equal?(item.amount, Decimal.new("-88.00"))
      assert item.next_due == ~D[2026-07-10]
    end

    test "an unanalyzed contract leaves the detected series in place", %{scope: scope} do
      transactions =
        monthly_series(scope, "Allianz", "-88.00", [
          ~D[2026-04-10],
          ~D[2026-05-10],
          ~D[2026-06-10]
        ])

      contract_with(scope, "Hausrat", transactions)

      assert [item] = Liquidity.recurring_items(scope)
      assert item.source == :subscription
      assert item.label == "Allianz"
    end

    test "keeps subscriptions whose counterparty no contract claims", %{scope: scope} do
      allianz =
        monthly_series(scope, "Allianz", "-88.00", [
          ~D[2026-04-10],
          ~D[2026-05-10],
          ~D[2026-06-10]
        ])

      monthly_series(scope, "Netflix", "-17.99", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      contract = contract_with(scope, "Hausrat", allianz)
      {:ok, _} = Contracts.analyze(scope, contract)

      labels = scope |> Liquidity.recurring_items() |> Enum.map(& &1.label) |> Enum.sort()
      assert labels == ["Hausrat", "Netflix"]
    end

    test "ignores a cancelled subscription", %{scope: scope} do
      # Last booking far enough back that the detector calls it cancelled,
      # but a later unrelated booking keeps the dataset's reference date current.
      monthly_series(scope, "Altes Abo", "-9.99", [
        ~D[2026-01-05],
        ~D[2026-02-05],
        ~D[2026-03-05]
      ])

      transaction_fixture(scope, %{booking_date: ~D[2026-07-01], payee: "Bäcker"})

      refute Enum.any?(Liquidity.recurring_items(scope), &(&1.label == "Altes Abo"))
    end
  end

  describe "forecast/2" do
    test "projects the opening balance forward over the recurring items", %{scope: scope} do
      account_fixture(scope, %{"balance" => "2000", "balance_date" => "2026-07-09"})

      monthly_series(scope, "Netflix", "-20.00", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 60)

      assert forecast.start_date == @today
      assert forecast.end_date == ~D[2026-09-07]
      assert Decimal.equal?(forecast.opening_balance, Decimal.new("2000"))

      # 06.07. was already due when the window opens, 06.08. and 06.09. follow.
      assert Enum.map(forecast.events, & &1.due_date) == [
               ~D[2026-07-06],
               ~D[2026-08-06],
               ~D[2026-09-06]
             ]

      assert Decimal.equal?(forecast.closing_balance, Decimal.new("1940.00"))
    end

    test "defaults to the configured horizon", %{scope: scope} do
      forecast = Liquidity.forecast(scope, today: @today)

      assert Date.diff(forecast.end_date, forecast.start_date) ==
               Liquidity.default_horizon_days() - 1
    end

    test "works with no data at all", %{scope: scope} do
      forecast = Liquidity.forecast(scope, today: @today)

      assert forecast.events == []
      assert Decimal.equal?(forecast.low_point.balance, Decimal.new(0))
    end

    test "spreads variable spending over the weeks, on Mondays", %{scope: scope} do
      account_fixture(scope, %{"balance" => "5000", "balance_date" => "2026-07-05"})
      groceries(scope)

      # 400 € a month are 400 × 12 / 52 = 92,31 € a week; 06.07. is a Monday.
      forecast = Liquidity.forecast(scope, today: ~D[2026-07-06], horizon_days: 28)

      assert Enum.map(forecast.events, & &1.date) ==
               [~D[2026-07-06], ~D[2026-07-13], ~D[2026-07-20], ~D[2026-07-27]]

      assert Enum.all?(forecast.events, &(&1.source == :variable))
      assert Enum.all?(forecast.events, &Decimal.equal?(&1.amount, Decimal.new("-92.31")))
      assert Decimal.equal?(forecast.closing_balance, Decimal.new("4630.76"))
    end

    test "charges only the rest of the current week today", %{scope: scope} do
      account_fixture(scope, %{"balance" => "5000", "balance_date" => "2026-07-08"})
      groceries(scope)

      # Thursday: four days (Thu–Sun) are left until the weekly rate starts.
      forecast = Liquidity.forecast(scope, today: ~D[2026-07-09], horizon_days: 7)

      assert [rest, weekly] = forecast.events
      assert rest.date == ~D[2026-07-09]
      assert rest.label == "Variable Ausgaben (Rest der Woche)"
      assert Decimal.equal?(rest.amount, Decimal.new("-52.75"))
      assert weekly.date == ~D[2026-07-13]
      assert Decimal.equal?(weekly.amount, Decimal.new("-92.31"))
    end

    test "keeps the weekly dates when the forecast moves on by a day", %{scope: scope} do
      account_fixture(scope, %{"balance" => "5000", "balance_date" => "2026-07-08"})
      groceries(scope)

      weekly_dates = fn today ->
        scope
        |> Liquidity.forecast(today: today, horizon_days: 30)
        |> Map.fetch!(:events)
        |> Enum.reject(&(&1.date == today))
        |> Enum.map(& &1.date)
      end

      assert weekly_dates.(~D[2026-07-09]) -- weekly_dates.(~D[2026-07-10]) == []
    end

    test "projects over 365 days", %{scope: scope} do
      account_fixture(scope, %{"balance" => "1000", "balance_date" => "2026-07-09"})

      monthly_series(scope, "Netflix", "-10.00", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 365)

      assert Date.diff(forecast.end_date, forecast.start_date) == 364
      assert length(forecast.events) >= 12
    end
  end

  describe "standing orders" do
    test "turns an active standing order into an item", %{scope: scope} do
      standing_order(scope, %{"creditor_name" => "Vermieter", "interval" => "monthly"})

      assert [item] = Liquidity.recurring_items(scope)
      assert item.source == :standing_order
      assert item.label == "Vermieter"
      assert item.cadence == :monthly
      # The stored amount is positive; the forecast books it as an expense.
      assert Decimal.equal?(item.amount, Decimal.new("-900"))
      assert item.next_due == ~D[2026-07-20]
    end

    test "maps a weekly interval", %{scope: scope} do
      standing_order(scope, %{"interval" => "weekly"})

      assert [%{cadence: :weekly}] = Liquidity.recurring_items(scope)
    end

    test "projects from the schedule anchor, not from a clamped due date",
         %{scope: scope} do
      order = standing_order(scope, %{"next_due_on" => ~D[2026-08-31]})

      # What `StandingOrders` does after a run: only the next date moves.
      order
      |> Ecto.Changeset.change(%{next_due_on: ~D[2026-09-30]})
      |> Finance.Repo.update!()

      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 120)

      assert forecast.events
             |> Enum.filter(&(&1.source == :standing_order))
             |> Enum.map(& &1.date) == [~D[2026-09-30], ~D[2026-10-31]]
    end

    test "carries the end date into the item", %{scope: scope} do
      standing_order(scope, %{"end_on" => ~D[2026-12-31]})

      assert [%{until: ~D[2026-12-31]}] = Liquidity.recurring_items(scope)
    end

    test "replaces the detected series for the same counterparty", %{scope: scope} do
      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-20],
        ~D[2026-05-20],
        ~D[2026-06-20]
      ])

      standing_order(scope, %{"creditor_name" => "Vermieter"})

      assert [item] = Liquidity.recurring_items(scope)
      assert item.source == :standing_order
    end

    test "an inactive standing order is ignored", %{scope: scope} do
      standing_order(scope, %{"active" => false})

      assert Liquidity.recurring_items(scope) == []
    end
  end

  describe "variable_spend/2" do
    test "is nil without history", %{scope: scope} do
      assert Liquidity.variable_spend(scope, today: @today) == nil
    end

    test "needs at least two complete months", %{scope: scope} do
      transaction_fixture(scope, %{
        booking_date: ~D[2026-06-10],
        payee: "Supermarkt",
        amount: "-300.00"
      })

      assert Liquidity.variable_spend(scope, today: @today) == nil
    end

    test "uses the median of the monthly totals and ignores the current month",
         %{scope: scope} do
      groceries(scope)

      transaction_fixture(scope, %{
        booking_date: ~D[2026-07-05],
        payee: "Supermarkt D",
        amount: "-999.00"
      })

      variable = Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(variable.monthly, Decimal.new("400.00"))
      assert Decimal.equal?(variable.lowest, Decimal.new("300.00"))
      assert Decimal.equal?(variable.highest, Decimal.new("500.00"))
      assert variable.months == 3
      assert variable.variance_pct == 25.0
    end

    test "excludes recurring series", %{scope: scope} do
      monthly_series(scope, "Netflix", "-20.00", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      groceries(scope)

      assert %{monthly: monthly} = Liquidity.variable_spend(scope, today: @today)
      assert Decimal.equal?(monthly, Decimal.new("400.00"))
    end

    test "excludes a subscription cancelled within the window", %{scope: scope} do
      # Last charged in April, so cancelled by July — it won't recur, and its
      # April payment must not inflate the estimate either.
      monthly_series(scope, "Fitnessstudio", "-250.00", [
        ~D[2026-02-05],
        ~D[2026-03-05],
        ~D[2026-04-05]
      ])

      groceries(scope)

      assert %{monthly: monthly, lowest: lowest} =
               Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(monthly, Decimal.new("400.00"))
      assert Decimal.equal?(lowest, Decimal.new("300.00"))
      assert Liquidity.recurring_items(scope) == []
    end

    test "ignores self transfers between own accounts", %{scope: scope} do
      groceries(scope)

      transaction_fixture(scope, %{
        booking_date: ~D[2026-04-12],
        payee: "Max Mustermann",
        payer: "Max Mustermann",
        amount: "-700.00",
        purpose: "Übertrag Tagesgeld"
      })

      assert %{monthly: monthly} = Liquidity.variable_spend(scope, today: @today)
      assert Decimal.equal?(monthly, Decimal.new("400.00"))
    end

    test "ignores bookings tagged einmalig", %{scope: scope} do
      groceries(scope)

      # Without the tag, May would rise to 1,200 and June (500) would become
      # the median.
      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-20],
        payee: "Zahnarztpraxis",
        amount: "-800.00",
        purpose: "Rechnung Behandlung",
        tags: ["Einmalig", "gesundheit"]
      })

      assert %{monthly: monthly, highest: highest} =
               Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(monthly, Decimal.new("400.00"))
      assert Decimal.equal?(highest, Decimal.new("500.00"))
    end

    test "breaks the estimate down by the categories of the median month",
         %{scope: scope} do
      groceries(scope)
      drugstore = group_fixture(scope, "Drogerie")

      # May becomes the median month (450): uncategorised 400 + Drogerie 50.
      # The April booking sits in a month the median doesn't pick.
      for {date, amount} <- [{~D[2026-05-15], "-50.00"}, {~D[2026-04-15], "-20.00"}] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Drogeriemarkt #{date}",
          amount: amount,
          group_id: drugstore.id
        })
      end

      assert %{monthly: monthly, categories: categories} =
               Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(monthly, Decimal.new("450.00"))

      assert [
               %{name: nil, monthly: uncategorised, weekly: uncategorised_weekly},
               %{name: "Drogerie", monthly: drugstore_monthly, weekly: drugstore_weekly}
             ] = categories

      assert Decimal.equal?(uncategorised, Decimal.new("400.00"))
      assert Decimal.equal?(uncategorised_weekly, Decimal.new("92.31"))
      assert Decimal.equal?(drugstore_monthly, Decimal.new("50.00"))
      assert Decimal.equal?(drugstore_weekly, Decimal.new("11.54"))
    end

    test "averages the categories of the two middle months", %{scope: scope} do
      drugstore = group_fixture(scope, "Drogerie")

      for {date, amount, group_id} <- [
            {~D[2026-05-10], "-300.00", nil},
            {~D[2026-06-10], "-400.00", nil},
            {~D[2026-06-12], "-100.00", drugstore.id}
          ] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Laden #{date}",
          amount: amount,
          group_id: group_id
        })
      end

      assert %{monthly: monthly, categories: categories} =
               Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(monthly, Decimal.new("400.00"))

      assert [%{name: nil, monthly: uncategorised}, %{name: "Drogerie", monthly: drugstore}] =
               categories

      assert Decimal.equal?(uncategorised, Decimal.new("350.00"))
      assert Decimal.equal?(drugstore, Decimal.new("50.00"))
    end

    test "excludes older spellings of a direct debit's creditor", %{scope: scope} do
      groceries(scope)

      # Grouped by the creditor's IBAN into one subscription labelled with the
      # newest spelling; the older bookings must not count as variable spend.
      for {date, payee} <- [
            {~D[2026-03-05], "VATTENFALL EUROPE SALES"},
            {~D[2026-04-05], "VATTENFALL EUROPE SALES"},
            {~D[2026-05-05], "VATTENFALL EUROPE SALES"},
            {~D[2026-06-05], "Vattenfall Europe Sales GmbH"}
          ] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: payee,
          amount: "-100.00",
          iban: "DE12500105170648489890",
          transaction_type: "FOLGELASTSCHRIFT",
          purpose: "Strom #{date}"
        })
      end

      assert %{monthly: monthly} = Liquidity.variable_spend(scope, today: @today)
      assert Decimal.equal?(monthly, Decimal.new("400.00"))
    end

    test "ignores bookings in a transfer category", %{scope: scope} do
      groceries(scope)
      {:ok, etf} = Finance.Transactions.find_or_create_group(scope.user.id, "ETF")
      etf |> Ecto.Changeset.change(transfer: true) |> Repo.update!()

      # A securities purchase from the depot clearing account: no counterparty,
      # so the subscription detector can't claim it.
      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-07],
        payee: nil,
        payer: nil,
        amount: "-800.00",
        purpose: "VANG.FTSE A.-WO.U.ETF ISIN: IE00B3RBWM25",
        group_id: etf.id
      })

      assert %{monthly: monthly, categories: categories} =
               Liquidity.variable_spend(scope, today: @today)

      assert Decimal.equal?(monthly, Decimal.new("400.00"))
      refute Enum.any?(categories, &(&1.name == "ETF"))
    end

    test "counts bookings with other tags", %{scope: scope} do
      groceries(scope)

      transaction_fixture(scope, %{
        booking_date: ~D[2026-05-20],
        payee: "Zahnarztpraxis",
        amount: "-800.00",
        purpose: "Rechnung Behandlung",
        tags: ["gesundheit"]
      })

      assert %{monthly: monthly} = Liquidity.variable_spend(scope, today: @today)
      assert Decimal.equal?(monthly, Decimal.new("500.00"))
    end
  end

  describe "scenario/3" do
    test "compares a what-if against the unchanged projection", %{scope: scope} do
      account_fixture(scope, %{"balance" => "2000", "balance_date" => "2026-07-09"})

      result =
        Liquidity.scenario(
          scope,
          %{
            one_off_amount: Decimal.new("-1000"),
            one_off_date: ~D[2026-08-01],
            monthly_amount: nil
          },
          today: @today,
          horizon_days: 90
        )

      assert Decimal.equal?(result.baseline.closing_balance, Decimal.new("2000"))
      assert Decimal.equal?(result.scenario.closing_balance, Decimal.new("1000"))
      assert Decimal.equal?(result.closing_delta, Decimal.new("-1000"))
    end

    test "a monthly change accumulates over the horizon", %{scope: scope} do
      account_fixture(scope, %{"balance" => "0", "balance_date" => "2026-07-09"})

      result =
        Liquidity.scenario(
          scope,
          %{
            one_off_amount: nil,
            one_off_date: nil,
            monthly_amount: Decimal.new("500")
          },
          today: @today,
          horizon_days: 90
        )

      assert Decimal.equal?(result.closing_delta, Decimal.new("1500"))
    end
  end

  describe "overview/2" do
    setup %{scope: scope} do
      account_fixture(scope, %{"balance" => "2000", "balance_date" => "2026-07-09"})

      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      groceries(scope)
      :ok
    end

    test "matches forecast/2 and variable_spend/2 without a scenario", %{scope: scope} do
      overview = Liquidity.overview(scope, today: @today, horizon_days: 90)

      assert overview.forecast == Liquidity.forecast(scope, today: @today, horizon_days: 90)
      assert overview.variable == Liquidity.variable_spend(scope, today: @today)
      assert overview.scenario == nil
    end

    test "matches scenario/3 when adjustments are given", %{scope: scope} do
      adjustments = %{
        one_off_amount: Decimal.new("-1000"),
        one_off_date: ~D[2026-08-01],
        monthly_amount: nil
      }

      overview =
        Liquidity.overview(scope, today: @today, horizon_days: 90, adjustments: adjustments)

      assert overview.scenario ==
               Liquidity.scenario(scope, adjustments, today: @today, horizon_days: 90)

      assert overview.forecast == overview.scenario.baseline
    end

    test "an inactive scenario is left out", %{scope: scope} do
      adjustments = %{one_off_amount: nil, one_off_date: nil, monthly_amount: nil}

      overview = Liquidity.overview(scope, today: @today, adjustments: adjustments)

      assert overview.scenario == nil
    end
  end

  describe "tight?/2" do
    test "is false for an empty forecast", %{scope: scope} do
      forecast = Liquidity.forecast(scope, today: @today)
      refute Liquidity.tight?(forecast, Decimal.new("0"))
    end

    test "is true when a real forecast dips below the threshold", %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-09"})

      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 90)
      assert Liquidity.tight?(forecast, Decimal.new("0"))
    end
  end

  describe "balance_on/2" do
    test "picks the projected balance at the end of a given day", %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-09"})

      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 90)

      # The July rent is already overdue and lands on day one; August's
      # follows on the 1st.
      assert %{balance: july} = Liquidity.balance_on(forecast, ~D[2026-07-31])
      assert %{balance: august} = Liquidity.balance_on(forecast, ~D[2026-08-31])
      assert Decimal.equal?(Decimal.sub(july, august), Decimal.new("900.00"))
    end

    test "is nil outside the forecast window", %{scope: scope} do
      forecast = Liquidity.forecast(scope, today: @today, horizon_days: 30)

      assert Liquidity.balance_on(forecast, Date.add(@today, 60)) == nil
      assert Liquidity.balance_on(forecast, Date.add(@today, -1)) == nil
    end
  end
end
