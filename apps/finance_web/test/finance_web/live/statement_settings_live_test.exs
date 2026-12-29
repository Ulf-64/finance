defmodule FinanceWeb.StatementSettingsLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Repo
  alias Finance.Statements

  setup :register_and_log_in_user

  defp connected_account(scope) do
    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        aspsp_name: "DKB",
        metadata: %{"profile" => "testprofil"}
      })

    {:ok, account} = Accounts.create_account(scope, %{"name" => "Giro", "bank" => "DKB"})

    account
    |> Ecto.Changeset.change(bank_connection_id: connection.id)
    |> Repo.update!()
  end

  test "shows accounts and their retrieval capability", %{conn: conn, scope: scope} do
    account = connected_account(scope)
    {:ok, _offline} = Accounts.create_account(scope, %{"name" => "Bargeld"})

    {:ok, view, html} = live(conn, ~p"/statements/einstellungen")

    assert html =~ "Giro"
    assert html =~ "FinTS/HBCI"
    assert html =~ "Bargeld"
    assert html =~ "Von Offline-Konten können keine Kontoauszüge heruntergeladen werden."
    assert has_element?(view, "#statement-setting-#{account.id}")
    assert has_element?(view, "#fetch-statement-#{account.id}")
  end

  # Greying and the hint are pure CSS (:has) on the form; the test checks the
  # elements the selectors rely on.
  test "marks a schedule without automatic retrieval as reminder", %{conn: conn, scope: scope} do
    account = connected_account(scope)

    {:ok, view, _html} = live(conn, ~p"/statements/einstellungen")

    assert has_element?(view, "form.group#statement-setting-form-#{account.id}")

    assert has_element?(
             view,
             "#statement-setting-form-#{account.id} #statement-automatic-#{account.id} input[name=automatic]"
           )

    assert view
           |> element(
             "#statement-setting-form-#{account.id} #statement-manual-hint-#{account.id}"
           )
           |> render() =~ "Kein automatischer Abruf, nur über „Jetzt abrufen“"
  end

  test "saves the settings of an account", %{conn: conn, scope: scope} do
    account = connected_account(scope)

    {:ok, view, html} = live(conn, ~p"/statements/einstellungen")
    assert html =~ "Nächster Abruf: —"

    html =
      view
      |> form("#statement-setting-form-#{account.id}", %{
        "account_id" => account.id,
        "enabled" => "true",
        "automatic" => "true",
        "interval_months" => "3",
        "day_of_month" => "15",
        "protocol" => "fints"
      })
      |> render_submit()

    assert html =~ "Einstellungen für Giro gespeichert."

    setting = Statements.get_setting(scope, account)
    assert setting.enabled
    assert setting.automatic
    assert setting.interval_months == 3
    assert setting.day_of_month == 15
    assert setting.next_run_on
  end

  test "fetches statements for one account", %{conn: conn, scope: scope} do
    account = connected_account(scope)

    Application.put_env(:finance, :statements_stub_result, {:ok, %{entries: [entry()]}})
    on_exit(fn -> Application.delete_env(:finance, :statements_stub_result) end)

    {:ok, view, _html} = live(conn, ~p"/statements/einstellungen")

    view |> element("#fetch-statement-#{account.id}") |> render_click()

    html = wait_for(view, "1 Auszug gespeichert.")
    assert html =~ "1 Auszug gespeichert."
    assert [statement] = Statements.list(scope)
    assert statement.source == "fints"
  end

  defp entry do
    %{
      filename: "2026-00001.pdf",
      name: "Kontoauszug Januar",
      statement_date: ~D[2026-01-31],
      statement_number: 1,
      statement_year: 2026,
      identifiers: ["test:2026:1"],
      data: "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n"
    }
  end

  defp wait_for(view, text, attempts \\ 100) do
    html = render(view)

    cond do
      String.contains?(html, text) ->
        html

      attempts == 0 ->
        flunk("expected #{inspect(text)} in the rendered page")

      true ->
        Process.sleep(20)
        wait_for(view, text, attempts - 1)
    end
  end
end
