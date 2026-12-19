defmodule Finance.NotificationsTest do
  @moduledoc """
  The alert checks and, above all, the dedup ledger: running them twice over
  unchanged data must stay silent, because they're triggered on every import
  and again when classification drains.
  """
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.Notifications
  alias Finance.Notifications.Alert
  alias Finance.NotifierStub
  alias Finance.SentNotification
  alias Finance.Transactions

  @today ~D[2026-07-15]

  setup do
    NotifierStub.subscribe()
    :ok
  end

  defp received_notifications do
    receive do
      {:notification, text} -> [text | received_notifications()]
    after
      0 -> []
    end
  end

  defp over_budget(scope) do
    {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
    {:ok, group} = Transactions.update_group(group, %{budget_amount: "100"})

    transaction_fixture(scope, %{
      booking_date: @today,
      amount: "-250.00",
      payee: "Rewe",
      group_id: group.id
    })

    group
  end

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

  defp account_fixture(scope, attrs) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{"name" => "Giro", "iban" => "DE02120300000000202051"})
      )

    account
  end

  describe "get_settings/1" do
    test "creates defaults on first access", %{scope: scope} do
      settings = Notifications.get_settings(scope)

      assert settings.budget_alerts
      assert settings.anomaly_alerts
      assert settings.subscription_alerts
      assert settings.liquidity_alerts
      assert Decimal.equal?(settings.liquidity_threshold, Decimal.new(0))
    end

    test "returns the same row on repeat access", %{scope: scope} do
      assert Notifications.get_settings(scope).id == Notifications.get_settings(scope).id
    end
  end

  describe "update_settings/2" do
    test "persists the switches and the threshold", %{scope: scope} do
      settings = Notifications.get_settings(scope)

      assert {:ok, updated} =
               Notifications.update_settings(settings, %{
                 "budget_alerts" => false,
                 "liquidity_threshold" => "500"
               })

      refute updated.budget_alerts
      assert Decimal.equal?(updated.liquidity_threshold, Decimal.new("500"))
    end
  end

  describe "budget alerts" do
    test "announce a category over its monthly limit", %{scope: scope} do
      over_budget(scope)

      assert Notifications.run_checks(scope, today: @today) >= 1

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "über Budget"))
      assert text =~ "Lebensmittel"
      assert text =~ "250,00 €"
      assert text =~ "100,00 €"
      assert text =~ "Juli 2026"
    end

    test "stay quiet on a second run over unchanged data", %{scope: scope} do
      over_budget(scope)

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      assert Notifications.run_checks(scope, today: @today) == 0
      assert received_notifications() == []
    end

    test "stay quiet below the limit", %{scope: scope} do
      {:ok, group} = Transactions.find_or_create_group(scope.user.id, "Lebensmittel")
      {:ok, group} = Transactions.update_group(group, %{budget_amount: "1000"})

      transaction_fixture(scope, %{
        booking_date: @today,
        amount: "-250.00",
        group_id: group.id
      })

      Notifications.run_checks(scope, today: @today)
      refute Enum.any?(received_notifications(), &(&1 =~ "über Budget"))
    end

    test "are skipped when switched off", %{scope: scope} do
      over_budget(scope)

      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"budget_alerts" => false})

      Notifications.run_checks(scope, today: @today)
      refute Enum.any?(received_notifications(), &(&1 =~ "über Budget"))
    end
  end

  describe "subscription alerts" do
    test "the first run records the existing history without announcing it",
         %{scope: scope} do
      monthly_series(scope, "Netflix", "-17.99", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      Notifications.run_checks(scope, today: @today)

      refute Enum.any?(received_notifications(), &(&1 =~ "Neues Abo erkannt"))
    end

    test "a subscription appearing after the first run is announced",
         %{scope: scope} do
      Notifications.run_checks(scope, today: @today)
      received_notifications()

      monthly_series(scope, "Netflix", "-17.99", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      Notifications.run_checks(scope, today: @today)

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "Neues Abo erkannt"))
      assert text =~ "Netflix"
      assert text =~ "-17,99 €"
      assert text =~ "monatlich"
    end

    test "an incoming series is worded as income, not as a subscription",
         %{scope: scope} do
      Notifications.run_checks(scope, today: @today)
      received_notifications()

      # Incoming payments are grouped by `payer` — the sender is the
      # meaningful counterparty, `payee` is the user.
      for date <- [~D[2026-04-28], ~D[2026-05-28], ~D[2026-06-28]] do
        transaction_fixture(scope, %{
          booking_date: date,
          payer: "Arbeitgeber GmbH",
          amount: "3000.00",
          purpose: "Gehalt #{date}"
        })
      end

      Notifications.run_checks(scope, today: @today)

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "Arbeitgeber"))
      assert text =~ "Regelmäßiger Eingang erkannt"
      assert text =~ "+3.000,00 €"
    end

    test "an announced subscription is not announced again", %{scope: scope} do
      Notifications.run_checks(scope, today: @today)

      monthly_series(scope, "Netflix", "-17.99", [
        ~D[2026-04-05],
        ~D[2026-05-05],
        ~D[2026-06-05]
      ])

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      Notifications.run_checks(scope, today: @today)
      refute Enum.any?(received_notifications(), &(&1 =~ "Neues Abo erkannt"))
    end

    test "announces a price increase of an already-known subscription", %{scope: scope} do
      monthly_series(scope, "Netflix", "-9.99", [
        ~D[2026-03-05],
        ~D[2026-04-05],
        ~D[2026-05-05]
      ])

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      for date <- [~D[2026-06-05], ~D[2026-07-05]] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Netflix",
          amount: "-14.99",
          purpose: "Netflix #{date}"
        })
      end

      Notifications.run_checks(scope, today: @today)

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "teurer geworden"))
      assert text =~ "Netflix"
      assert text =~ "14,99 €"
      assert text =~ "9,99 €"
      assert text =~ "+50,"
    end

    test "a price drop is not announced", %{scope: scope} do
      monthly_series(scope, "Netflix", "-19.99", [
        ~D[2026-03-05],
        ~D[2026-04-05],
        ~D[2026-05-05]
      ])

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      monthly_series(scope, "Netflix", "-9.99", [~D[2026-06-05], ~D[2026-07-05]])

      Notifications.run_checks(scope, today: @today)

      refute Enum.any?(received_notifications(), &(&1 =~ "teurer geworden"))
    end

    test "a variable series does not alert on every swing above its median",
         %{scope: scope} do
      monthly_series(scope, "Telekom", "-40.00", [~D[2026-02-10]])
      monthly_series(scope, "Telekom", "-50.00", [~D[2026-03-10]])
      monthly_series(scope, "Telekom", "-45.00", [~D[2026-04-10]])
      monthly_series(scope, "Telekom", "-52.00", [~D[2026-05-10]])

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      monthly_series(scope, "Telekom", "-58.00", [~D[2026-06-10]])

      [telekom] =
        scope
        |> Transactions.detect_subscriptions()
        |> Enum.filter(&(&1.counterparty =~ "Telekom"))

      # Precondition: the detector does see a price change on a variable series.
      assert telekom.stability == :variable
      assert telekom.price_anomaly

      Notifications.run_checks(scope, today: @today)

      refute Enum.any?(received_notifications(), &(&1 =~ "teurer geworden"))
    end

    test "the price-change key ignores drift of a few cents" do
      key = fn to ->
        Alert.subscription_price_key(%{
          counterparty: "Stadtwerke",
          price_anomaly: %{from: Decimal.new("-100.00"), to: Decimal.new(to), delta_pct: 50.0}
        })
      end

      assert key.("-150.10") == key.("-149.95")
      refute key.("-150.00") == key.("-160.00")
    end

    test "an existing price change is seeded with the rest of the history", %{scope: scope} do
      monthly_series(scope, "Netflix", "-9.99", [
        ~D[2026-03-05],
        ~D[2026-04-05],
        ~D[2026-05-05]
      ])

      for date <- [~D[2026-06-05], ~D[2026-07-05]] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Netflix",
          amount: "-14.99",
          purpose: "Netflix #{date}"
        })
      end

      Notifications.run_checks(scope, today: @today)

      refute Enum.any?(received_notifications(), &(&1 =~ "teurer geworden"))
    end
  end

  describe "booking anomaly alerts" do
    defp stadtwerke_spike(scope) do
      for {date, amount} <- [
            {~D[2026-04-15], "-100.00"},
            {~D[2026-05-15], "-100.00"},
            {~D[2026-06-15], "-100.00"},
            {~D[2026-07-15], "-240.00"}
          ] do
        transaction_fixture(scope, %{
          booking_date: date,
          payee: "Stadtwerke",
          amount: amount,
          purpose: "Abschlag #{date}"
        })
      end
    end

    test "announces a booking far above the counterparty's usual amount", %{scope: scope} do
      Notifications.run_checks(scope, today: @today)
      received_notifications()

      stadtwerke_spike(scope)

      assert Notifications.run_checks(scope, today: @today) >= 1

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "ungewöhnlich teuer"))
      assert text =~ "Stadtwerke"
      assert text =~ "240,00 €"
      assert text =~ "100,00 €"
      assert text =~ "+140,0 %"
    end

    test "is announced once, not on every check", %{scope: scope} do
      Notifications.run_checks(scope, today: @today)
      stadtwerke_spike(scope)

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      assert Notifications.run_checks(scope, today: @today) == 0
      assert received_notifications() == []
    end

    test "the first run records existing anomalies without announcing them", %{scope: scope} do
      stadtwerke_spike(scope)

      Notifications.run_checks(scope, today: @today)

      refute Enum.any?(received_notifications(), &(&1 =~ "ungewöhnlich teuer"))
    end

    test "a user seeded before these alerts existed is not flooded with history",
         %{scope: scope} do
      # Simulates a user whose first check ran before booking anomalies and
      # price alerts were introduced: only the subscription marker exists.
      Repo.insert_all(SentNotification, [
        %{
          user_id: scope.user.id,
          key: "subscriptions:seeded",
          inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
        }
      ])

      stadtwerke_spike(scope)

      monthly_series(scope, "Netflix", "-9.99", [
        ~D[2026-03-05],
        ~D[2026-04-05],
        ~D[2026-05-05]
      ])

      monthly_series(scope, "Netflix", "-14.99", [~D[2026-06-05], ~D[2026-07-05]])

      Notifications.run_checks(scope, today: @today)
      texts = received_notifications()

      refute Enum.any?(texts, &(&1 =~ "ungewöhnlich teuer"))
      refute Enum.any?(texts, &(&1 =~ "teurer geworden"))
    end
  end

  describe "liquidity alerts" do
    test "warn when the projected low point falls below the threshold",
         %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-14"})

      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      Notifications.run_checks(scope, today: @today)

      # 500 € minus four rents in the 90-day window (the 01.07. one is
      # already overdue when the window opens).
      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
      assert text =~ "-3.100,00 €"
      assert text =~ "heute 500,00 €"
      assert text =~ "Ausgelöst durch Vermieter"
    end

    test "do not blame an income when the balance is already below the reserve",
         %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-14"})

      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"liquidity_threshold" => "800"})

      # The first projected booking is a salary that still leaves the balance
      # under the reserve — it raises the balance, so it can't be the trigger.
      monthly_series(scope, "Arbeitgeber", "100.00", [
        ~D[2026-04-20],
        ~D[2026-05-20],
        ~D[2026-06-20]
      ])

      Notifications.run_checks(scope, today: @today)

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
      refute text =~ "Ausgelöst durch"
    end

    test "a shortfall that has already begun is announced once, not every day",
         %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-14"})

      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"liquidity_threshold" => "800"})

      # Only income lies ahead, so the trough is always "today" — a date that
      # moves with every run.
      monthly_series(scope, "Arbeitgeber", "100.00", [
        ~D[2026-04-20],
        ~D[2026-05-20],
        ~D[2026-06-20]
      ])

      Notifications.run_checks(scope, today: @today)
      assert [_text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))

      Notifications.run_checks(scope, today: Date.add(@today, 1))
      refute Enum.any?(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
    end

    test "a shortfall that has already begun is announced again in a new month",
         %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-14"})

      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"liquidity_threshold" => "800"})

      Notifications.run_checks(scope, today: @today)
      assert [_text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))

      Notifications.run_checks(scope, today: ~D[2026-08-03])
      assert [_text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
    end

    test "respect a positive reserve", %{scope: scope} do
      account_fixture(scope, %{"balance" => "1000", "balance_date" => "2026-07-14"})

      monthly_series(scope, "Vermieter", "-600.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      scope
      |> Notifications.get_settings()
      |> Notifications.update_settings(%{"liquidity_threshold" => "800"})

      Notifications.run_checks(scope, today: @today)

      assert [text] = Enum.filter(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
      assert text =~ "Schwelle 800,00 €"
    end

    test "stay quiet while the balance holds", %{scope: scope} do
      account_fixture(scope, %{"balance" => "5000", "balance_date" => "2026-07-14"})

      monthly_series(scope, "Vermieter", "-600.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      Notifications.run_checks(scope, today: @today)
      refute Enum.any?(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
    end

    test "stay quiet for a user with no data at all", %{scope: scope} do
      assert Notifications.run_checks(scope, today: @today) == 0
      assert received_notifications() == []
    end

    test "the same predicted trough is announced only once", %{scope: scope} do
      account_fixture(scope, %{"balance" => "500", "balance_date" => "2026-07-14"})

      monthly_series(scope, "Vermieter", "-900.00", [
        ~D[2026-04-01],
        ~D[2026-05-01],
        ~D[2026-06-01]
      ])

      Notifications.run_checks(scope, today: @today)
      received_notifications()

      Notifications.run_checks(scope, today: @today)
      refute Enum.any?(received_notifications(), &(&1 =~ "Liquiditätswarnung"))
    end
  end

  describe "reset_history/1 and sent_count/1" do
    test "resetting makes the checks re-announce everything", %{scope: scope} do
      over_budget(scope)
      Notifications.run_checks(scope, today: @today)
      received_notifications()

      assert Notifications.sent_count(scope) >= 1
      assert Notifications.reset_history(scope) >= 1
      assert Notifications.sent_count(scope) == 0

      assert Notifications.run_checks(scope, today: @today) >= 1
      assert Enum.any?(received_notifications(), &(&1 =~ "über Budget"))
    end

    test "the internal seed marker is not counted as a sent alert", %{scope: scope} do
      Notifications.run_checks(scope, today: @today)
      assert Notifications.sent_count(scope) == 0
    end
  end

  describe "multi-user isolation" do
    test "one user's dedup history doesn't silence another's", %{scope: scope} do
      other = Finance.AccountsFixtures.user_scope_fixture()

      over_budget(scope)
      over_budget(other)

      assert Notifications.run_checks(scope, today: @today) >= 1
      assert Notifications.run_checks(other, today: @today) >= 1
    end
  end
end
