defmodule Finance.Contracts.DeadlineWorkerTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.AccountsFixtures

  alias Finance.Contracts
  alias Finance.Contracts.DeadlineWorker
  alias Finance.Notifications
  alias Finance.NotifierStub

  @today ~D[2027-01-10]

  setup do
    NotifierStub.subscribe()
    %{scope: user_scope_fixture()}
  end

  defp contract(scope, attrs) do
    {:ok, contract} = Contracts.create_contract(scope, Map.put(attrs, "name", "Handy"))
    contract
  end

  describe "remind_contract_deadlines/2" do
    test "reminds once of a deadline within the window", %{scope: scope} do
      # 3 months to 30.04.2027 -> deadline 31.01.2027, 21 days ahead.
      contract(scope, %{
        "ends_on" => "2027-04-30",
        "notice_months" => "3",
        "renewal_months" => "12"
      })

      assert Notifications.remind_contract_deadlines(scope, @today) == 1
      assert_received {:notification, text}
      assert text =~ "<b>Handy</b>: kündigen bis 31.01.2027"
      assert text =~ "um 12 Monate"

      assert Notifications.remind_contract_deadlines(scope, @today) == 0
      refute_received {:notification, _}
    end

    test "stays quiet outside the window, when disabled or without terms", %{scope: scope} do
      contract(scope, %{"ends_on" => "2027-12-31", "notice_months" => "3"})
      assert Notifications.remind_contract_deadlines(scope, @today) == 0

      settings = Notifications.get_settings(scope)
      {:ok, _} = Notifications.update_settings(settings, %{contract_reminder_days: 365})
      assert Notifications.remind_contract_deadlines(scope, @today) == 1
      assert_received {:notification, _}

      {:ok, _} =
        Notifications.update_settings(Notifications.get_settings(scope), %{
          contract_deadline_alerts: false
        })

      Contracts.create_contract(scope, %{"name" => "Ohne Frist"})
      assert Notifications.remind_contract_deadlines(scope, @today) == 0
      refute_received {:notification, _}
    end
  end

  describe "perform/1" do
    test "reminds every user with an upcoming deadline", %{scope: scope} do
      ends_on = Date.add(Date.utc_today(), 10)
      contract(scope, %{"ends_on" => Date.to_iso8601(ends_on), "notice_months" => "0"})

      assert :ok = perform_job(DeadlineWorker, %{})
      assert_received {:notification, text}
      assert text =~ "läuft der Vertrag bis"
    end
  end
end
