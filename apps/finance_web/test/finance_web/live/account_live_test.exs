defmodule FinanceWeb.AccountLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.AccountGroups
  alias Finance.Accounts

  describe "Index" do
    test "shows the summed current balances with today's date", %{conn: conn, scope: scope} do
      {:ok, _} =
        Accounts.create_account(scope, %{
          name: "Giro",
          iban: "DE89370400440532013000",
          balance: "1000.00"
        })

      {:ok, _} =
        Accounts.create_account(scope, %{
          name: "Tagesgeld",
          iban: "DE02120300000000202051",
          balance: "-250.50"
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      row = view |> element("#accounts-total-row") |> render()

      assert row =~ "Summe aktueller Salden"
      assert row =~ "749,50 €"
      assert row =~ Calendar.strftime(Date.utc_today(), "%d.%m.%Y")
    end

    test "shows other currencies in small type below the euro total", %{
      conn: conn,
      scope: scope
    } do
      {:ok, _} = Accounts.create_account(scope, %{name: "Giro", balance: "100.00"})

      {:ok, _} =
        Accounts.create_account(scope, %{name: "Dollar", balance: "50.00", currency: "USD"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert view |> element("#accounts-total-row p.text-4xl") |> render() =~ "100,00 €"
      refute view |> element("#accounts-total-row p.text-4xl") |> render() =~ "USD"
      assert view |> element("#accounts-total-other") |> render() =~ "50,00 USD"
    end

    test "hides the other-currency line for euro-only accounts", %{conn: conn, scope: scope} do
      {:ok, _} = Accounts.create_account(scope, %{name: "Giro", balance: "100.00"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      refute has_element?(view, "#accounts-total-other")
    end

    test "hides the total row when no accounts exist", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/accounts")

      refute has_element?(view, "#accounts-total-row")
    end

    test "marks closed accounts and excludes them from the total", %{
      conn: conn,
      scope: scope
    } do
      {:ok, open} =
        Accounts.create_account(scope, %{
          name: "Offen",
          iban: "DE89370400440532013000",
          balance: "100.00"
        })

      {:ok, closed} =
        Accounts.create_account(scope, %{
          name: "Alt",
          iban: "DE02120300000000202051",
          balance: "50.00",
          closed: true
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert has_element?(view, "#account-row-#{open.id}")
      assert has_element?(view, "#account-row-#{closed.id}", "geschlossen")

      row = view |> element("#accounts-total-row") |> render()
      assert row =~ "100,00 €"
      refute row =~ "150,00 €"
    end
  end

  describe "bank logos" do
    test "shows the stored bank logo instead of the initial", %{conn: conn, scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{name: "Giro", bank: "comdirect", balance: "1"})

      {:ok, view, _html} = live(conn, ~p"/accounts")
      assert has_element?(view, "#account-row-#{account.id} .merchant-avatar", "C")

      {:ok, _} =
        Finance.Merchants.store_upload(
          scope,
          "bank:comdirect",
          Finance.Merchants.IconSourceStub.png(),
          "image/png"
        )

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert has_element?(
               view,
               "#account-row-#{account.id} img[src^='/merchants/bank%3Acomdirect']"
             )

      refute has_element?(view, "#account-row-#{account.id} .merchant-avatar")
    end

    test "falls back to the account name's logo when the bank has none",
         %{conn: conn, scope: scope} do
      # The bank field holds the IBAN issuer, the account name the service.
      {:ok, account} =
        Accounts.create_account(scope, %{name: "Strike.me", bank: "Banking Circle", balance: "1"})

      {:ok, _} =
        Finance.Merchants.store_upload(
          scope,
          "bank:strike.me",
          Finance.Merchants.IconSourceStub.png(),
          "image/png"
        )

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert has_element?(
               view,
               "#account-row-#{account.id} img[src^='/merchants/bank%3Astrike.me']"
             )
    end
  end

  describe "removing an account" do
    test "removes the account and its bookings", %{conn: conn, scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{name: "Giro", iban: "DE89370400440532013000"})

      transaction =
        Finance.TransactionsFixtures.transaction_fixture(scope, %{account_id: account.id})

      {:ok, view, _html} = live(conn, ~p"/accounts")
      assert has_element?(view, "#account-row-#{account.id}")

      view |> element("#account-row-#{account.id} button", "Löschen") |> render_click()

      refute has_element?(view, "#account-row-#{account.id}")
      assert Accounts.list_accounts(scope) == []
      refute Finance.Repo.get(Finance.Transaction, transaction.id)
    end

    test "also removes the bank connection card when it was the last account", %{
      conn: conn,
      scope: scope
    } do
      connection =
        Finance.BankingFixtures.bank_connection_fixture(scope, %{
          provider: "hanseatic",
          aspsp_name: "Hanseatic Bank"
        })

      {:ok, account} =
        Accounts.create_account(scope, %{name: "Hanseatic", iban: "DE89370400440532013000"})

      account =
        account
        |> Ecto.Changeset.change(bank_connection_id: connection.id)
        |> Finance.Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/accounts")
      assert has_element?(view, "#bank-connection-#{connection.id}")

      view |> element("#account-row-#{account.id} button", "Löschen") |> render_click()

      refute has_element?(view, "#account-row-#{account.id}")
      refute has_element?(view, "#bank-connection-#{connection.id}")
    end
  end

  describe "broker sync (stubbed sources)" do
    test "trade republic imports the cash account only", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/accounts/connect")

      view |> element("#mode-list") |> render_click()
      view |> element("#choose-service-trade-republic") |> render_click()
      view |> element("#protocol-trade_republic") |> render_click()

      view
      |> element("#trade-republic-form")
      |> render_submit(%{"phone" => "+491701234567", "pin" => "1234"})

      view |> element("#trade-republic-approval-form") |> render_submit(%{"code" => ""})

      assert has_element?(view, "#connect-done")

      assert [account] = Accounts.list_accounts(scope)
      assert account.bank == "Trade Republic"
      assert Finance.Depots.list_depots(scope) == []

      connection =
        Finance.Repo.get_by!(Finance.Banking.BankConnection,
          user_id: scope.user.id,
          provider: "trade_republic"
        )

      {:ok, accounts_view, _html} = live(conn, ~p"/accounts")
      assert has_element?(accounts_view, "#broker-sync-now-#{connection.id}")
      refute has_element?(accounts_view, "#sync-now-#{connection.id}")
      refute has_element?(accounts_view, "#reconnect-#{connection.id}")
    end

    test "cancel returns to the connection method step", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/accounts/connect")

      view |> element("#mode-list") |> render_click()
      view |> element("#choose-service-trade-republic") |> render_click()
      view |> element("#protocol-trade_republic") |> render_click()
      view |> element("#trade-republic-flow button", "Abbrechen") |> render_click()

      assert has_element?(view, "#connect-protocol")
      refute has_element?(view, "#trade-republic-flow")
    end
  end

  describe "manual account types" do
    test "edits a cash account without an IBAN and manual attributes", %{
      conn: conn,
      scope: scope
    } do
      {:ok, account} =
        Accounts.create_account(scope, %{"name" => "Bargeld", "type" => "Bargeld"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#account-row-#{account.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#account-form-element", %{
        account: %{
          owner: "Max Mustermann",
          overdraft_limit: "500.00",
          sort: "2",
          closed: "false"
        }
      })
      |> render_submit()

      account = Accounts.get_account!(scope, account.id)
      assert account.name == "Bargeld"
      assert account.type == "Bargeld"
      assert is_nil(account.iban)
      assert account.owner == "Max Mustermann"
      assert Decimal.equal?(account.overdraft_limit, Decimal.new("500.00"))
      assert account.sort == 2
      refute account.closed

      assert has_element?(view, "#account-row-#{account.id}", "Bargeld")
    end

    test "keeps the closed checkbox unchecked while validating an open account", %{
      conn: conn,
      scope: scope
    } do
      {:ok, account} =
        Accounts.create_account(scope, %{
          name: "Giro",
          iban: "DE89370400440532013000"
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#account-row-#{account.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#account-form-element", account: %{name: "Giro neu", closed: "false"})
      |> render_change()

      refute has_element?(
               view,
               "#account-form-element input[type=checkbox][name='account[closed]'][checked]"
             )

      view
      |> form("#account-form-element", account: %{name: "Giro neu", closed: "true"})
      |> render_change()

      assert has_element?(
               view,
               "#account-form-element input[type=checkbox][name='account[closed]'][checked]"
             )
    end
  end

  describe "account groups" do
    test "creates a group from the form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#new-account-group") |> render_click()

      view
      |> form("#account-group-form-element", account_group: %{name: "Privat", parent_id: ""})
      |> render_submit()

      refute has_element?(view, "#account-group-form")
      assert has_element?(view, "[id^=account-group-row-]", "Privat")
    end

    test "creates a group with icon, sort and perspective", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#new-account-group") |> render_click()

      view
      |> form("#account-group-form-element", %{
        account_group: %{
          name: "Banken",
          parent_id: "",
          icon: "hero-building-library",
          sort: "2",
          perspective: "Privat"
        }
      })
      |> render_submit()

      [group] = AccountGroups.list(scope)
      assert group.icon == "hero-building-library"
      assert group.sort == 2
      assert group.perspective == "Privat"
    end

    test "shows accounts below their group with the summed balance", %{
      conn: conn,
      scope: scope
    } do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})
      {:ok, banken} = AccountGroups.create(scope, %{"name" => "Banken", "parent_id" => privat.id})

      {:ok, giro} =
        Accounts.create_account(scope, %{
          name: "Giro",
          iban: "DE89370400440532013000",
          balance: "1000.00",
          account_group_id: banken.id
        })

      {:ok, tagesgeld} =
        Accounts.create_account(scope, %{
          name: "Tagesgeld",
          iban: "DE02120300000000202051",
          balance: "500.00",
          account_group_id: privat.id
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert has_element?(view, "#account-group-row-#{privat.id}[data-depth='0']", "1.500,00 €")
      assert has_element?(view, "#account-group-row-#{banken.id}[data-depth='1']", "1.000,00 €")
      assert has_element?(view, "#account-row-#{giro.id}[data-depth='2']")
      assert has_element?(view, "#account-row-#{tagesgeld.id}[data-depth='1']")
    end

    test "assigns an account to a group via the edit form", %{conn: conn, scope: scope} do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})

      {:ok, giro} =
        Accounts.create_account(scope, %{name: "Giro", iban: "DE89370400440532013000"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#account-row-#{giro.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#account-form-element", account: %{account_group_id: privat.id})
      |> render_submit()

      assert Accounts.get_account!(scope, giro.id).account_group_id == privat.id
      assert has_element?(view, "#account-row-#{giro.id}[data-depth='1']")
    end

    test "collapses and expands a group", %{conn: conn, scope: scope} do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})
      {:ok, banken} = AccountGroups.create(scope, %{"name" => "Banken", "parent_id" => privat.id})

      {:ok, giro} =
        Accounts.create_account(scope, %{
          name: "Giro",
          iban: "DE89370400440532013000",
          account_group_id: privat.id
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='true']")
      assert has_element?(view, "#account-group-row-#{banken.id}")
      assert has_element?(view, "#account-row-#{giro.id}")

      view |> element("#toggle-group-#{privat.id}") |> render_click()

      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='false']")
      refute has_element?(view, "#account-group-row-#{banken.id}")
      refute has_element?(view, "#account-row-#{giro.id}")

      view |> element("#toggle-group-#{privat.id}") |> render_click()

      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='true']")
      assert has_element?(view, "#account-group-row-#{banken.id}")
      assert has_element?(view, "#account-row-#{giro.id}")
    end

    test "keeps groups collapsed when the list reloads", %{conn: conn, scope: scope} do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#toggle-group-#{privat.id}") |> render_click()

      view |> element("#new-account-group") |> render_click()

      view
      |> form("#account-group-form-element", account_group: %{name: "Arbeit"})
      |> render_submit()

      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='false']")
      refute has_element?(view, "[id^=account-row-]")
    end

    test "remembers collapsed groups across page loads", %{conn: conn, scope: scope} do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})

      {:ok, view, _html} = live(conn, ~p"/accounts")
      view |> element("#toggle-group-#{privat.id}") |> render_click()

      {:ok, view, _html} = live(conn, ~p"/accounts")
      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='false']")

      view |> element("#toggle-group-#{privat.id}") |> render_click()

      {:ok, view, _html} = live(conn, ~p"/accounts")
      assert has_element?(view, "#toggle-group-#{privat.id}[aria-expanded='true']")
    end

    test "deleting a group moves its accounts up", %{conn: conn, scope: scope} do
      {:ok, privat} = AccountGroups.create(scope, %{"name" => "Privat"})

      {:ok, giro} =
        Accounts.create_account(scope, %{
          name: "Giro",
          iban: "DE89370400440532013000",
          account_group_id: privat.id
        })

      {:ok, view, _html} = live(conn, ~p"/accounts")

      view |> element("#account-group-row-#{privat.id} button", "Löschen") |> render_click()

      refute has_element?(view, "#account-group-row-#{privat.id}")
      assert has_element?(view, "#account-row-#{giro.id}[data-depth='0']")
      assert is_nil(Accounts.get_account!(scope, giro.id).account_group_id)
    end
  end

  describe "Strike" do
    test "hides the Strike button without an API key", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/accounts")

      refute has_element?(view, "#sync-strike")
    end

    test "shows the Strike button and reports a failed sync", %{conn: conn} do
      previous = Application.get_env(:finance, :strike)
      # Port 1 refuses connections, so the sync fails without network access.
      Application.put_env(:finance, :strike, api_key: "key", base_url: "http://127.0.0.1:1")
      on_exit(fn -> Application.put_env(:finance, :strike, previous) end)

      {:ok, view, _html} = live(conn, ~p"/accounts")

      assert view |> element("#sync-strike") |> render_click() =~
               "Strike-Salden konnten nicht abgerufen werden."
    end
  end
end
