defmodule FinanceWeb.ConnectLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Banking.FinTSState
  alias Finance.Banking.PinCache
  alias Finance.Repo

  setup :register_and_log_in_user

  @redirect "https://app.test/banking/callback"
  @aspsp %{"name" => "DKB", "country" => "DE"}

  defp wait_for(view, predicate, attempts \\ 200)
  defp wait_for(_view, _predicate, 0), do: flunk("condition not met")

  defp wait_for(view, predicate, attempts) do
    html = render(view)

    if predicate.(html) do
      html
    else
      Process.sleep(10)
      wait_for(view, predicate, attempts - 1)
    end
  end

  defp identify_dkb(view) do
    view
    |> element("#identifier-form")
    |> render_submit(%{"identifier" => "12030000", "bank_name" => ""})
  end

  defp open_service(view, id) do
    view |> element("#mode-list") |> render_click()
    view |> element("#choose-service-" <> id) |> render_click()
  end

  test "renders the first step with identifier and service list", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/accounts/connect")

    assert html =~ "Kontoeinrichtung"
    assert has_element?(view, "#connect-steps")
    assert has_element?(view, "#connect-bank")
    assert has_element?(view, "#identifier-form")
    refute has_element?(view, "#bank-search")

    view |> element("#mode-list") |> render_click()

    assert has_element?(view, "#bank-search")
    assert has_element?(view, "#choose-service-comdirect")
    assert has_element?(view, "#choose-service-deutsche-kreditbank-dkb")
    assert has_element?(view, "#choose-service-hanseatic-bank")
    assert has_element?(view, "#choose-service-trade-republic")
  end

  test "filters the service list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")
    view |> element("#mode-list") |> render_click()

    view |> element("#bank-search-form") |> render_change(%{"search" => "com"})

    assert has_element?(view, "#choose-service-comdirect")
    refute has_element?(view, "#choose-service-deutsche-kreditbank-dkb")
    refute has_element?(view, "#choose-service-hanseatic-bank")
  end

  test "lists FinTS banks from the bank info database", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")
    view |> element("#mode-list") |> render_click()

    assert has_element?(view, "#choose-service-sparkasse-hannover-25050180")
    assert has_element?(view, "#choose-service-abtsgm-nder-bank-raiffeisen-60069673")
    # comdirect is already covered by the dedicated entry.
    refute has_element?(view, "#choose-service-commerzbank-gf-comdirect-20041133")
    refute has_element?(view, "#more-services")
  end

  test "prefills bank code and server for a FinTS bank from the list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "sparkasse-hannover-25050180")
    view |> element("#protocol-fints") |> render_click()

    assert has_element?(view, "#fints-bank-code[value='25050180']")

    assert has_element?(
             view,
             "#fints-server[value='https://banking-ni4.s-fints-pt-ni.de/fints30']"
           )
  end

  test "identifies a FinTS bank by bank code", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view
    |> element("#identifier-form")
    |> render_submit(%{"identifier" => "25050180", "bank_name" => ""})

    assert render(view) =~ "Sparkasse Hannover"
    view |> element("#protocol-fints") |> render_click()

    assert has_element?(
             view,
             "#fints-server[value='https://banking-ni4.s-fints-pt-ni.de/fints30']"
           )
  end

  test "identifies a bank by bank code and offers PSD2", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view
    |> element("#identifier-form")
    |> render_submit(%{"identifier" => "12030000", "bank_name" => ""})

    assert has_element?(view, "#connect-protocol")
    assert render(view) =~ "Deutsche Kreditbank (DKB)"
    assert has_element?(view, "#protocol-psd2")
    assert has_element?(view, "#protocol-offline")
    refute has_element?(view, "#protocol-comdirect")
  end

  test "does not offer PSD2 when it is disabled", %{conn: conn} do
    previous = Application.get_env(:finance, :psd2_enabled)
    Application.put_env(:finance, :psd2_enabled, false)
    on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view
    |> element("#identifier-form")
    |> render_submit(%{"identifier" => "12030000", "bank_name" => ""})

    assert has_element?(view, "#protocol-fints")
    refute has_element?(view, "#protocol-psd2")
  end

  test "identifies a bank by IBAN and derives the bank code", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view
    |> element("#identifier-form")
    |> render_submit(%{
      "identifier" => "DE45 2004 1133 1234 5678 90",
      "bank_name" => ""
    })

    assert has_element?(view, "#connect-protocol")
    assert render(view) =~ "Comdirect"
    assert render(view) =~ "BLZ 20041133"
    assert has_element?(view, "#protocol-psd2")
    assert has_element?(view, "#protocol-fints")
    refute has_element?(view, "#protocol-comdirect")
    assert has_element?(view, "#protocol-offline")
  end

  test "rejects an invalid IBAN", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    html =
      view
      |> element("#identifier-form")
      |> render_submit(%{"identifier" => "DE00 2004 1133 1234 5678 90", "bank_name" => ""})

    assert html =~ "Die IBAN ist ungültig"
    assert has_element?(view, "#connect-bank")
    refute has_element?(view, "#connect-protocol")
  end

  test "asks for the bank name when the bank code is unknown", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    html =
      view
      |> element("#identifier-form")
      |> render_submit(%{"identifier" => "99999999", "bank_name" => ""})

    assert html =~ "Bank nicht im Verzeichnis"
    assert has_element?(view, "#connect-bank")
  end

  test "offers the direct connection for a selected service", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "hanseatic-bank")

    assert has_element?(view, "#connect-protocol")
    assert has_element?(view, "#protocol-hanseatic")
    assert has_element?(view, "#protocol-offline")
    refute has_element?(view, "#protocol-comdirect")
  end

  test "starts the PSD2 redirect and marks the wizard as return target", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "comdirect")
    view |> element("#protocol-psd2") |> render_click()

    assert {:error, {:redirect, %{to: url}}} =
             view |> element("#start-psd2") |> render_click()

    assert url =~ "https://bank.example/auth"
    assert url =~ "state="

    connection = Repo.get_by!(BankConnection, user_id: scope.user.id, status: "pending")
    assert connection.metadata["return_to"] == "accounts_connect"
  end

  test "shows the completion after the PSD2 callback", %{conn: conn, scope: scope} do
    {:ok, %{connection: connection}} =
      Banking.start_auth(scope, @aspsp, @redirect, metadata: %{"return_to" => "accounts_connect"})

    {:ok, connection} = Banking.complete_auth(scope, connection.state, "code-1")

    {:ok, view, html} = live(conn, ~p"/accounts/connect?verbunden=#{connection.id}")

    assert has_element?(view, "#connect-done")
    assert html =~ "Stub Giro"
    assert has_element?(view, "#connect-to-accounts")
  end

  test "completes a Hanseatic Bank login", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "hanseatic-bank")
    view |> element("#protocol-hanseatic") |> render_click()
    assert has_element?(view, "#hanseatic-form")

    view
    |> element("#hanseatic-form")
    |> render_submit(%{"login_id" => "0123456789", "password" => "secret"})

    assert has_element?(view, "#hanseatic-approval-form")

    view
    |> element("#hanseatic-approval-form")
    |> render_submit(%{"code" => ""})

    assert has_element?(view, "#connect-done")
    html = render(view)
    assert html =~ "Hanseatic Bank GenialCard 3456"
    assert html =~ "Hanseatic Bank Tagesgeld 2051"
  end

  test "keeps the login form after a wrong Hanseatic password", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "hanseatic-bank")
    view |> element("#protocol-hanseatic") |> render_click()

    view
    |> element("#hanseatic-form")
    |> render_submit(%{"login_id" => "FAIL", "password" => "wrong"})

    assert render(view) =~ "Benutzername oder Passwort ist falsch"
    assert has_element?(view, "#hanseatic-form")
    assert Repo.all(Finance.Account) == []
  end

  test "creates an offline account", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view
    |> element("#identifier-form")
    |> render_submit(%{
      "identifier" => "DE89 3704 0044 0532 0130 00",
      "bank_name" => "Commerzbank"
    })

    assert has_element?(view, "#protocol-offline")
    refute has_element?(view, "#protocol-psd2")

    view |> element("#protocol-offline") |> render_click()
    assert has_element?(view, "#offline-account-form")

    view
    |> element("#offline-account-form")
    |> render_submit(%{
      "account" => %{
        "name" => "Bargeld",
        "type" => "Bargeld",
        "iban" => "DE89 3704 0044 0532 0130 00",
        "bank" => "Commerzbank",
        "currency" => "EUR",
        "icon" => "hero-banknotes"
      }
    })

    assert has_element?(view, "#connect-done")
    assert [account] = Accounts.list_accounts(scope)
    assert account.name == "Bargeld"
    assert account.currency == "EUR"
  end

  test "creates an offline account without choosing a bank", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view |> element("#offline-without-bank") |> render_click()
    assert has_element?(view, "#offline-account-form")
    refute has_element?(view, "#offline-account-form input[name='account[bank]'][value]")

    view
    |> element("#offline-account-form")
    |> render_submit(%{
      "account" => %{
        "name" => "Crypto.com Visa",
        "type" => "Kreditkarte",
        "bank" => "Crypto.com",
        "currency" => "EUR"
      }
    })

    assert has_element?(view, "#connect-done")
    assert [account] = Accounts.list_accounts(scope)
    assert account.name == "Crypto.com Visa"
    assert account.bank == "Crypto.com"
    assert account.iban == nil
  end

  test "goes back to the bank step from the offline form without a bank", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    view |> element("#offline-without-bank") |> render_click()
    view |> element("#connect-credentials button[phx-click='back']") |> render_click()

    assert has_element?(view, "#connect-bank")
    refute has_element?(view, "#connect-protocol")
  end

  test "offers the native FinTS form", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "comdirect")
    view |> element("#protocol-fints") |> render_click()

    assert has_element?(view, "#fints-profile-form")
    assert has_element?(view, "#fints-profile[value='comdirect']")
    assert has_element?(view, "#fints-bank-code[value='20041111']")
    assert has_element?(view, "#fints-server[value='https://fints.comdirect.de/fints']")
    refute has_element?(view, "#fints-owner")
    refute has_element?(view, "#fints-tan-mode")
    assert render(view) =~ "fints_states"
  end

  test "lists an existing native profile and starts the native sync", %{
    conn: conn,
    scope: scope
  } do
    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        aspsp_name: "comdirect bank",
        institution_id: "20041111",
        metadata: %{"profile" => "comdirect"}
      })

    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "comdirect")
    view |> element("#protocol-fints") |> render_click()

    assert has_element?(view, ~s(input[phx-value-profile="comdirect"]))
    view |> element(~s(input[phx-value-profile="comdirect"])) |> render_click()
    assert has_element?(view, "#start-fints")

    {:ok, _state} =
      %FinTSState{
        bank_connection_id: connection.id,
        system_id: "SYSTEM",
        user_id: "99999999",
        customer_id: "99999999",
        endpoint: "https://example.invalid/fints"
      }
      |> Repo.insert()

    PinCache.put({scope.user.id, "comdirect"}, "12345")
    on_exit(fn -> PinCache.delete({scope.user.id, "comdirect"}) end)

    previous = Application.get_env(:fints, :transport)

    Application.put_env(:fints, :transport, fn _url, _body, _opts ->
      {:error, :timeout}
    end)

    on_exit(fn -> Application.put_env(:fints, :transport, previous) end)

    view |> element("#start-fints") |> render_click()
    wait_for(view, &(&1 =~ "Zeitüberschreitung"))

    assert Repo.get!(Finance.Banking.BankConnection, connection.id)
  end

  test "does not list another user's native profile", %{conn: conn} do
    other_scope =
      Finance.AccountsFixtures.user_fixture() |> Finance.Accounts.Scope.for_user()

    bank_connection_fixture(other_scope, %{
      provider: "fints",
      aspsp_name: "comdirect bank",
      metadata: %{"profile" => "comdirect"}
    })

    {:ok, view, _html} = live(conn, ~p"/accounts/connect")
    open_service(view, "comdirect")
    view |> element("#protocol-fints") |> render_click()

    refute has_element?(view, ~s(input[phx-value-profile="comdirect"]))
    assert has_element?(view, "#fints-profile-form")
  end

  test "submits the native setup to the native client", %{conn: conn} do
    parent = self()
    previous = Application.get_env(:fints, :transport)

    Application.put_env(:fints, :transport, fn _url, _body, _opts ->
      send(parent, :native_transport)
      {:error, :stop}
    end)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:fints, :transport, previous),
        else: Application.delete_env(:fints, :transport)
    end)

    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "comdirect")
    view |> element("#protocol-fints") |> render_click()

    view
    |> element("#fints-profile-form")
    |> render_submit(%{"fints" => %{"login" => "99999999"}})

    wait_for(view, &(&1 =~ "PIN erforderlich"))
    view |> element("#fints-tan-form") |> render_submit(%{"tan" => "12345"})

    assert_receive :native_transport, 2_000
  end

  test "rejects an unsafe FinTS profile name", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")
    identify_dkb(view)
    view |> element("#protocol-fints") |> render_click()

    view
    |> element("#fints-profile-form")
    |> render_submit(%{"fints" => %{"profile" => "../evil"}})

    assert render(view) =~ "Profilname darf nur"
    refute has_element?(view, "#fints-tan-dialog")
  end

  test "goes back to the previous step", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/accounts/connect")

    open_service(view, "comdirect")
    assert has_element?(view, "#connect-protocol")

    view |> element("#connect-back") |> render_click()
    assert has_element?(view, "#connect-bank")

    view |> element("#mode-identifier") |> render_click()
    assert has_element?(view, "#identifier-form")
  end

  test "restarts the wizard from the completion step", %{conn: conn, scope: scope} do
    {:ok, %{connection: connection}} =
      Banking.start_auth(scope, @aspsp, @redirect, metadata: %{"return_to" => "accounts_connect"})

    {:ok, connection} = Banking.complete_auth(scope, connection.state, "code-1")

    {:ok, view, _html} = live(conn, ~p"/accounts/connect?verbunden=#{connection.id}")
    view |> element("#connect-restart") |> render_click()

    assert has_element?(view, "#connect-bank")
    refute has_element?(view, "#connect-done")
  end
end
