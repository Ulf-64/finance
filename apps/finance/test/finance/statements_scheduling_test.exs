defmodule Finance.StatementsSchedulingTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Repo
  alias Finance.StatementSetting
  alias Finance.Statements
  alias Finance.Statements.FetchWorker
  alias Finance.Statements.ScheduleWorker
  alias Finance.Statements.SourceStub

  @pdf "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"

  defp connected_account(scope, attrs \\ %{}, connection_attrs \\ %{}) do
    connection =
      bank_connection_fixture(
        scope,
        Map.merge(
          %{
            provider: "fints",
            aspsp_name: "DKB",
            metadata: %{"profile" => "testprofil"}
          },
          connection_attrs
        )
      )

    {:ok, account} =
      Accounts.create_account(
        scope,
        Map.merge(%{"name" => "Giro", "bank" => "DKB"}, attrs)
      )

    {:ok, account} =
      account
      |> Ecto.Changeset.change(bank_connection_id: connection.id)
      |> Repo.update()

    account
  end

  defp enable(scope, account, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          "enabled" => true,
          "automatic" => true,
          "interval_months" => 1,
          "day_of_month" => 1,
          "protocol" => "fints"
        },
        attrs
      )

    {:ok, setting} = Statements.update_setting(scope, account, attrs)
    setting
  end

  defp schedule(scope, account, next_run_on) do
    setting = Statements.get_or_default_setting(scope, account)

    setting
    |> Ecto.Changeset.change(
      enabled: true,
      automatic: true,
      interval_months: 1,
      day_of_month: 1,
      next_run_on: next_run_on
    )
    |> Repo.insert_or_update!()
  end

  defp entry(filename, content \\ @pdf) do
    %{
      filename: filename,
      name: "Kontoauszug",
      statement_date: ~D[2026-01-31],
      statement_number: 1,
      statement_year: 2026,
      identifiers: ["test:#{filename}"],
      data: @pdf <> content
    }
  end

  test "stores interval, day and the next run", %{scope: scope} do
    account = connected_account(scope)

    setting = enable(scope, account, %{"interval_months" => 3, "day_of_month" => 15})

    assert setting.enabled
    assert setting.automatic
    assert setting.interval_months == 3
    assert setting.day_of_month == 15
    assert setting.protocol == "fints"
    assert Date.compare(setting.next_run_on, Date.utc_today()) in [:eq, :gt]
  end

  test "disabling clears the schedule", %{scope: scope} do
    account = connected_account(scope)
    enabled = enable(scope, account)
    assert enabled.next_run_on

    setting = enable(scope, account, %{"enabled" => false})

    assert setting.next_run_on == nil
  end

  test "advance_run skips missed intervals" do
    setting = %StatementSetting{
      interval_months: 1,
      day_of_month: 1,
      next_run_on: ~D[2026-01-01]
    }

    assert Statements.advance_run(setting, ~D[2026-04-15]) == ~D[2026-05-01]
  end

  test "due settings are enabled, automatic and due today", %{scope: scope} do
    today = Date.utc_today()
    due = connected_account(scope, %{"name" => "Fällig"})
    manual = connected_account(scope, %{"name" => "Manuell"})
    future = connected_account(scope, %{"name" => "Zukunft"})
    disabled = connected_account(scope, %{"name" => "Inaktiv"})

    schedule(scope, due, Date.add(today, -1))

    manual_setting = schedule(scope, manual, Date.add(today, -1))
    Repo.update!(Ecto.Changeset.change(manual_setting, automatic: false))

    schedule(scope, future, Date.add(today, 1))

    disabled_setting = schedule(scope, disabled, Date.add(today, -1))
    Repo.update!(Ecto.Changeset.change(disabled_setting, enabled: false))

    assert [%StatementSetting{account_id: account_id}] = Statements.due_settings(today)
    assert account_id == due.id
  end

  test "reports which accounts can deliver statements", %{scope: scope} do
    connected = connected_account(scope)
    assert {:ok, "fints"} = Statements.capability(connected)

    {:ok, offline} = Accounts.create_account(scope, %{"name" => "Bargeld"})
    assert {:error, :offline} = Statements.capability(offline)

    psd2 =
      connected_account(
        scope,
        %{"name" => "PSD2"},
        %{provider: "enable_banking"}
      )

    assert {:error, :psd2} = Statements.capability(psd2)

    other = connected_account(scope, %{"name" => "Hanseatic"}, %{provider: "hanseatic"})
    assert {:error, {:unsupported, "DKB"}} = Statements.capability(other)
  end

  test "a manual fetch stores the new statement and records the run", %{scope: scope} do
    account = connected_account(scope)
    enable(scope, account)

    SourceStub.put_result({:ok, %{entries: [entry("2026-00001.pdf")]}})

    assert {:ok, %{new: 1, skipped: 0, errors: []}} = Statements.fetch(scope, account)

    assert [statement] = Statements.list(scope)
    assert statement.source == "fints"
    refute statement.imported
    assert statement.statement_number == 1

    setting = Statements.get_setting(scope, account)
    assert setting.last_status == "new"
    assert setting.last_new_count == 1
    assert setting.last_run_at
    refute setting.retry_daily
  end

  test "an automatic run without new statements retries tomorrow", %{scope: scope} do
    account = connected_account(scope)
    setting = schedule(scope, account, Date.utc_today())

    SourceStub.put_result({:ok, %{entries: []}})

    assert {:ok, %{new: 0}} = Statements.fetch(scope, account, mode: :auto)

    setting = Repo.reload!(setting)
    assert setting.last_status == "empty"
    assert setting.retry_daily
    assert setting.next_run_on == Date.add(Date.utc_today(), 1)
  end

  test "an automatic run with new statements advances the interval", %{scope: scope} do
    account = connected_account(scope)
    setting = schedule(scope, account, Date.utc_today())

    SourceStub.put_result({:ok, %{entries: [entry("2026-00001.pdf")]}})

    assert {:ok, %{new: 1}} = Statements.fetch(scope, account, mode: :auto)

    setting = Repo.reload!(setting)
    refute setting.retry_daily
    assert Date.compare(setting.next_run_on, Date.utc_today()) == :gt
  end

  test "a failed run records a readable error", %{scope: scope} do
    account = connected_account(scope)
    enable(scope, account)

    SourceStub.put_error({:statements_dir, :eacces})

    assert {:error, {:statements_dir, :eacces}} = Statements.fetch(scope, account)

    setting = Statements.get_setting(scope, account)
    assert setting.last_status == "error"
    assert setting.last_error =~ "Speicherort"
  end

  test "the fetch worker stores statements of its account", %{scope: scope} do
    account = connected_account(scope)
    enable(scope, account)
    SourceStub.put_result({:ok, %{entries: [entry("2026-00001.pdf")]}})

    assert :ok = perform_job(FetchWorker, %{"account_id" => account.id})
    assert length(Statements.list(scope)) == 1
  end

  test "the schedule worker enqueues due accounts only", %{scope: scope} do
    due = connected_account(scope, %{"name" => "Fällig"})
    future = connected_account(scope, %{"name" => "Zukunft"})

    schedule(scope, due, Date.utc_today())
    schedule(scope, future, Date.add(Date.utc_today(), 7))

    assert :ok = perform_job(ScheduleWorker, %{})

    assert_enqueued(worker: FetchWorker, args: %{account_id: due.id})
    refute_enqueued(worker: FetchWorker, args: %{account_id: future.id})
  end
end
