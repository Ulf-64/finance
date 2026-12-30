defmodule FinanceWeb.ContractLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.TransactionsFixtures

  setup :register_and_log_in_user

  alias Finance.Contracts
  alias Finance.Contracts.Deadline

  defp premium(scope, date, amount, payee) do
    transaction_fixture(scope, %{
      booking_date: date,
      payee: payee,
      amount: amount,
      purpose: "Beitrag #{date}"
    })
  end

  defp rising_contract(scope) do
    a = premium(scope, ~D[2023-03-01], "-420.00", "Allianz Vers.-AG RG 4711")
    b = premium(scope, ~D[2024-03-01], "-455.00", "ALLIANZ VERSICHERUNGS-AG 0815")
    c = premium(scope, ~D[2025-03-03], "-512.00", "Allianz Versicherung AG")

    {:ok, contract} = Contracts.create_contract(scope, %{"name" => "KFZ-Versicherung"})

    contract =
      Enum.reduce([a, b, c], contract, fn tx, acc ->
        {:ok, updated} = Contracts.add_transaction(scope, acc, tx.id)
        updated
      end)

    {:ok, contract} = Contracts.analyze(scope, contract)
    contract
  end

  describe "index" do
    test "renders the empty state", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/contracts")

      assert html =~ "Verträge"
      assert html =~ "Noch keine Verträge"
    end

    test "lists a contract with its trend", %{conn: conn, scope: scope} do
      contract = rising_contract(scope)

      {:ok, view, html} = live(conn, ~p"/contracts")

      assert has_element?(view, "#contract-#{contract.id}")
      assert html =~ "KFZ-Versicherung"
      assert html =~ "teurer"
      assert html =~ "jährlich"
    end

    test "creates a contract and selects it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/contracts")

      view |> element("#new-contract") |> render_click()
      assert has_element?(view, "#new-contract-form")

      html =
        view
        |> form("#new-contract-form", contract: %{name: "Hausrat"})
        |> render_submit()

      assert html =~ "Vertrag angelegt"
      assert has_element?(view, "#contract-detail")
      assert html =~ "Zu wenig Historie"
    end

    test "rejects a duplicate name", %{conn: conn, scope: scope} do
      {:ok, _} = Contracts.create_contract(scope, %{"name" => "Hausrat"})

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#new-contract") |> render_click()

      html =
        view
        |> form("#new-contract-form", contract: %{name: "Hausrat"})
        |> render_submit()

      assert html =~ "existiert bereits"
    end
  end

  describe "detail" do
    test "shows the price history and the renegotiation hint", %{conn: conn, scope: scope} do
      contract = rising_contract(scope)

      {:ok, view, _html} = live(conn, ~p"/contracts")
      html = view |> element("#contract-#{contract.id}") |> render_click()

      # Each premium, and the step-over-step increases.
      assert html =~ "-420,00 €"
      assert html =~ "-455,00 €"
      assert html =~ "-512,00 €"
      assert html =~ "+35,00 €"
      assert html =~ "+57,00 €"
      assert html =~ "+12,5 %"
      # first -> latest
      assert html =~ "+21,9 %"

      assert has_element?(view, "#rising-hint")
    end

    test "removes an assigned booking", %{conn: conn, scope: scope} do
      contract = rising_contract(scope)
      [first | _] = contract.transactions

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      assert has_element?(view, "#member-#{first.id}")

      view
      |> element("#member-#{first.id} button", "Entfernen")
      |> render_click()

      refute has_element?(view, "#member-#{first.id}")
    end

    test "offers same-counterparty suggestions and assigns them", %{conn: conn, scope: scope} do
      a = premium(scope, ~D[2024-01-05], "-90.00", "HUK-COBURG")
      b = premium(scope, ~D[2025-01-05], "-99.00", "HUK-COBURG")

      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Hausrat"})
      {:ok, contract} = Contracts.add_transaction(scope, contract, a.id)

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      assert has_element?(view, "#suggestion-#{b.id}")

      html = view |> element("#add-all-suggestions") |> render_click()

      assert html =~ "1 Buchung zugeordnet"
      assert has_element?(view, "#member-#{b.id}")
      refute has_element?(view, "#suggestion-#{b.id}")
    end

    test "assigns a booking found via free-text search", %{conn: conn, scope: scope} do
      a = premium(scope, ~D[2024-06-01], "-200.00", "Provinzial Versicherung")
      odd = premium(scope, ~D[2025-06-01], "-230.00", "PROV. RHEINLAND AG")

      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Rechtsschutz"})
      {:ok, contract} = Contracts.add_transaction(scope, contract, a.id)

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      # The differing payee text is not a suggestion — that's the whole point.
      refute has_element?(view, "#suggestion-#{odd.id}")

      view
      |> element("form[phx-change=\"search\"]")
      |> render_change(%{"q" => "RHEINLAND"})

      assert has_element?(view, "#result-#{odd.id}")

      view |> element("#result-#{odd.id} button", "Zuordnen") |> render_click()

      assert has_element?(view, "#member-#{odd.id}")
    end

    test "deletes a contract without touching the bookings", %{conn: conn, scope: scope} do
      contract = rising_contract(scope)
      [first | _] = contract.transactions

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      html = view |> element("#contract-detail button", "Löschen") |> render_click()

      assert html =~ "Vertrag gelöscht"
      refute has_element?(view, "#contract-#{contract.id}")
      assert Finance.Transactions.get_transaction!(scope, first.id)
    end
  end

  describe "notice terms" do
    test "saves the terms and shows the next deadline", %{conn: conn, scope: scope} do
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Mobilfunk"})
      ends_on = Date.utc_today() |> Date.add(200) |> Date.end_of_month()

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      view
      |> form("#contract-terms-form", %{
        "terms" => %{
          "ends_on" => Date.to_iso8601(ends_on),
          "notice_months" => "1",
          "notice_basis" => "term_end",
          "renewal_months" => "12"
        }
      })
      |> render_submit()

      saved = Contracts.get_contract!(scope, contract.id)
      assert saved.ends_on == ends_on
      assert saved.notice_months == 1
      assert saved.renewal_months == 12

      deadline = Deadline.deadline(ends_on, 1)

      assert view |> element("#contract-deadline") |> render() =~
               Calendar.strftime(deadline, "%d.%m.%Y")

      assert has_element?(view, "#contract-#{contract.id}-deadline")
    end

    test "requires a term end for a notice to the end of the term", %{conn: conn, scope: scope} do
      {:ok, contract} = Contracts.create_contract(scope, %{"name" => "Fitness"})

      {:ok, view, _html} = live(conn, ~p"/contracts")
      view |> element("#contract-#{contract.id}") |> render_click()

      html =
        view
        |> form("#contract-terms-form", %{
          "terms" => %{"ends_on" => "", "notice_months" => "3", "notice_basis" => "term_end"}
        })
        |> render_submit()

      assert html =~ "für eine Frist zum Laufzeitende nötig"
      assert Contracts.get_contract!(scope, contract.id).notice_months == nil
      refute has_element?(view, "#contract-deadline")
    end
  end

  describe "analysis queue" do
    test "shows the pending banner and re-queues on demand", %{conn: conn, scope: scope} do
      contract = rising_contract(scope)

      {:ok, view, html} = live(conn, ~p"/contracts")
      refute html =~ "vom Agenten geprüft"

      view |> element("#analyze-all") |> render_click()

      assert render(view) =~ "1 Vertrag zur Prüfung vorgemerkt"
      assert Contracts.get_contract!(scope, contract.id).last_analyzed_at == nil
    end
  end

  describe "access" do
    test "requires a logged-in user", %{conn: conn} do
      conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.delete_session(:user_token)

      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/contracts")
    end
  end
end
