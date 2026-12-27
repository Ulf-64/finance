defmodule Finance.Banking.SyncTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Account
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Banking.Stub
  alias Finance.Banking.Sync
  alias Finance.Repo
  alias Finance.Transaction

  setup %{scope: scope} do
    {:ok, %{connection: connection}} =
      Banking.start_auth(scope, %{"name" => "DKB", "country" => "DE"}, "https://app.test/cb")

    {:ok, connection} = Banking.complete_auth(scope, connection.state, "code")
    [account] = connection.accounts

    %{connection: connection, account: account, scope: scope}
  end

  defp provider_transaction(overrides \\ %{}) do
    Map.merge(
      %{
        "entry_reference" => "tx-1",
        "transaction_amount" => %{"currency" => "EUR", "amount" => "-42.50"},
        "creditor" => %{"name" => "Rewe"},
        "creditor_account" => %{"iban" => "DE89370400440532013000"},
        "debtor" => %{"name" => "Max Mustermann"},
        "debtor_account" => %{"iban" => "DE00000000000000000000"},
        "remittance_information" => ["Wocheneinkauf"],
        "bank_transaction_code" => %{"description" => "Kartenzahlung"},
        "status" => "BOOK",
        "booking_date" => "2026-01-03",
        "value_date" => "2026-01-02"
      },
      overrides
    )
  end

  defp put_balances do
    Stub.put_balances(%{
      "balances" => [
        %{
          "balance_type" => "CLBD",
          "balance_amount" => %{"amount" => "1234.56", "currency" => "EUR"}
        },
        %{
          "balance_type" => "ITAV",
          "balance_amount" => %{"amount" => "500.00", "currency" => "EUR"}
        }
      ]
    })
  end

  defp count_transactions(account) do
    Repo.aggregate(
      from(t in Transaction, where: t.account_id == ^account.id),
      :count,
      :id
    )
  end

  test "writes balances and transactions, and is idempotent", %{
    connection: connection,
    account: account
  } do
    put_balances()

    Stub.put_transactions(%{
      "transactions" => [provider_transaction()],
      "continuation_key" => nil
    })

    assert {:ok, %{inserted: 1, updated: 0, adopted: 0}} = Sync.run(connection.id)

    account = Repo.get!(Account, account.id)
    assert Decimal.equal?(account.balance, Decimal.new("1234.56"))
    assert Decimal.equal?(account.available_balance, Decimal.new("500.00"))
    assert account.balance_date == Date.utc_today()
    assert count_transactions(account) == 1

    transaction = Repo.get_by!(Transaction, account_id: account.id, external_id: "tx-1")
    assert transaction.status == "BOOK"
    assert Decimal.equal?(transaction.amount, Decimal.new("-42.50"))

    assert {:ok, %{inserted: 0, updated: 1}} = Sync.run(connection.id)
    assert count_transactions(account) == 1
  end

  test "announces the start and the end of a sync", %{connection: connection, scope: scope} do
    Banking.subscribe(scope)
    id = connection.id

    assert {:ok, _counts} = Sync.run(id)

    assert_received {:banking_sync_started, ^id}
    assert_received {:banking_synced, ^id}
  end

  test "stores capital incomes from the imported bookings", %{
    connection: connection,
    scope: scope
  } do
    put_balances()

    Stub.put_transactions(%{
      "transactions" => [
        provider_transaction(%{
          "entry_reference" => "div-1",
          "transaction_amount" => %{"currency" => "EUR", "amount" => "12.34"},
          "debtor" => %{"name" => "SAP SE"},
          "remittance_information" => ["Bardividende DE0007164600"],
          "booking_date" => "2026-05-01",
          "value_date" => "2026-05-01"
        })
      ]
    })

    assert {:ok, %{inserted: 1}} = Sync.run(connection.id)

    assert [%{kind: "dividend", isin: "DE0007164600", source: "account"}] =
             Finance.CapitalIncomes.list_incomes(scope)
  end

  test "follows continuation keys across pages", %{connection: connection, account: account} do
    put_balances()

    Stub.put_transactions(fn _uid, opts ->
      case Keyword.get(opts, :continuation_key) do
        nil ->
          {:ok,
           %{
             transactions: [provider_transaction(%{"entry_reference" => "page-1"})],
             continuation_key: "next"
           }}

        "next" ->
          {:ok,
           %{
             transactions: [
               provider_transaction(%{
                 "entry_reference" => "page-2",
                 "booking_date" => "2026-01-04"
               })
             ],
             continuation_key: nil
           }}
      end
    end)

    assert {:ok, %{inserted: 2}} = Sync.run(connection.id)
    assert count_transactions(account) == 2
  end

  test "updates a pending transaction to booked instead of inserting it again", %{
    connection: connection,
    account: account
  } do
    put_balances()
    Stub.put_transactions(%{"transactions" => [provider_transaction(%{"status" => "PDNG"})]})

    assert {:ok, %{inserted: 1}} = Sync.run(connection.id)

    Stub.put_transactions(%{"transactions" => [provider_transaction(%{"status" => "BOOK"})]})
    assert {:ok, %{inserted: 0, updated: 1}} = Sync.run(connection.id)

    assert count_transactions(account) == 1
    assert Repo.get_by!(Transaction, account_id: account.id, external_id: "tx-1").status == "BOOK"
  end

  test "adopts a matching CSV row instead of duplicating it", %{
    connection: connection,
    account: account,
    scope: scope
  } do
    csv_row =
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-01-03],
        value_date: ~D[2026-01-02],
        amount: "-42.50",
        payee: "Rewe",
        purpose: "Wocheneinkauf",
        notes: "vom CSV-Import",
        tags: ["privat"]
      })

    put_balances()

    Stub.put_transactions(%{
      "transactions" => [
        provider_transaction(%{"remittance_information" => ["Wocheneinkauf Karte"]})
      ]
    })

    assert {:ok, %{inserted: 0, adopted: 1}} = Sync.run(connection.id)
    assert count_transactions(account) == 1

    adopted = Repo.get!(Transaction, csv_row.id)
    assert adopted.external_id == "tx-1"
    assert adopted.notes == "vom CSV-Import"
    assert adopted.tags == ["privat"]
  end

  test "marks the connection expired when the provider rejects the session", %{
    connection: connection
  } do
    put_balances()

    Stub.put_transactions(fn _uid, _opts ->
      {:error, {:enable_banking, 401, %{"error" => "session expired"}}}
    end)

    assert {:discard, {:enable_banking, 401, _}} = Sync.run(connection.id)
    assert Repo.get!(BankConnection, connection.id).status == "expired"
  end

  test "skips an inactive connection", %{connection: connection} do
    {:ok, connection} =
      connection
      |> BankConnection.sync_changeset(%{status: "revoked"})
      |> Repo.update()

    assert {:ok, :skipped} = Sync.run(connection.id)
  end

  test "skips connections that are not served by the PSD2 provider", %{connection: connection} do
    {:ok, connection} =
      connection
      |> change(provider: "comdirect_rest")
      |> Repo.update()

    assert {:ok, :skipped} = Sync.run(connection.id)
  end

  test "returns rate_limited and the worker snoozes", %{connection: connection} do
    put_balances()

    Stub.put_transactions(fn _uid, _opts ->
      {:error, {:enable_banking, 429, %{"error" => "too many requests"}}}
    end)

    assert {:rate_limited, _errors} = Sync.run(connection.id)

    assert {:snooze, 900} =
             Finance.Banking.SyncWorker.perform(%Oban.Job{
               args: %{"connection_id" => connection.id}
             })
  end
end
