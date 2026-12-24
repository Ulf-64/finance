defmodule Finance.Banking.FinTSTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Account
  alias Finance.Banking.BankConnection
  alias Finance.Banking.LedgerImport
  alias Finance.CapitalIncomes
  alias Finance.Depot
  alias Finance.Holding
  alias Finance.Repo
  alias Finance.Transaction

  @iban "DE54500105173424724776"

  @payload %{
    "bank" => "dkb",
    "bank_name" => "DKB",
    "blz" => "12030000",
    "from" => "2026-08-01",
    "to" => "2026-11-10",
    "fetched_at" => "2026-11-10T09:00:00Z",
    "accounts" => [
      %{
        "iban" => @iban,
        "bic" => "BYLADEM1001",
        "accountnumber" => "123",
        "subaccount" => nil,
        "blz" => "12030000",
        "balance" => %{
          "amount" => "1234.56",
          "currency" => "EUR",
          "date" => "2026-11-10",
          "status" => "C"
        },
        "transactions" => [
          %{
            "external_id" => "e2e-1",
            "booking_date" => "2026-11-09",
            "value_date" => "2026-11-09",
            "amount" => "-12.34",
            "currency" => "EUR",
            "payee" => "REWE",
            "payer" => nil,
            "iban" => "DE89370400440532013000",
            "purpose" => "Wocheneinkauf",
            "end_to_end_reference" => "e2e-1",
            "customer_reference" => "K-1",
            "transaction_type" => "Kartenzahlung",
            "status" => "BOOK",
            "raw" => %{}
          },
          %{
            "external_id" => "e2e-2",
            "booking_date" => "2026-11-01",
            "value_date" => "2026-11-01",
            "amount" => "1500.00",
            "currency" => "EUR",
            "payee" => nil,
            "payer" => "Arbeitgeber",
            "iban" => "DE00000000000000000000",
            "purpose" => "Gehalt",
            "end_to_end_reference" => nil,
            "customer_reference" => nil,
            "transaction_type" => "Gutschrift",
            "status" => "BOOK",
            "raw" => %{}
          }
        ]
      }
    ]
  }

  defp import_payload(scope, payload) do
    LedgerImport.import_payload(scope, payload, provider: "fints", source: "fints_elixir")
  end

  defp count_transactions(account) do
    Repo.aggregate(from(t in Transaction, where: t.account_id == ^account.id), :count, :id)
  end

  test "imports accounts, balances and transactions", %{scope: scope} do
    assert {:ok, summary} = import_payload(scope, @payload)

    assert summary.accounts == 1
    assert summary.inserted == 2
    assert summary.updated == 0
    assert summary.adopted == 0

    connection = Repo.get!(BankConnection, summary.connection_id)
    assert connection.provider == "fints"
    assert connection.status == "active"
    assert connection.aspsp_name == "DKB"
    assert connection.last_synced_at == ~U[2026-11-10 09:00:00Z]

    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)
    assert Decimal.equal?(account.balance, Decimal.new("1234.56"))
    assert account.balance_date == ~D[2026-11-10]
    assert account.external_id == @iban
    assert count_transactions(account) == 2

    debit = Repo.get_by!(Transaction, account_id: account.id, external_id: "e2e-1")
    assert Decimal.equal?(debit.amount, Decimal.new("-12.34"))
    assert debit.payee == "REWE"
    assert debit.payer == nil
    assert debit.purpose == "Wocheneinkauf"

    credit = Repo.get_by!(Transaction, account_id: account.id, external_id: "e2e-2")
    assert credit.payer == "Arbeitgeber"
    assert credit.payee == nil
  end

  test "moves an existing account with the same IBAN to the connection", %{scope: scope} do
    {:ok, offline} =
      Finance.Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => @iban,
        "balance" => "0"
      })

    assert {:ok, summary} = import_payload(scope, @payload)

    account = Repo.get!(Account, offline.id)
    assert account.bank_connection_id == summary.connection_id
    assert count_transactions(account) == 2
  end

  test "is idempotent on a second import", %{scope: scope} do
    assert {:ok, _summary} = import_payload(scope, @payload)

    assert {:ok, summary} = import_payload(scope, @payload)
    assert summary.inserted == 0
    assert summary.updated == 2

    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)
    assert count_transactions(account) == 2
  end

  test "warns about bookings it has to drop", %{scope: scope} do
    # A booking date the client could not parse arrives as nil.
    undated = %{
      "external_id" => "no-date",
      "booking_date" => nil,
      "amount" => "-9.99",
      "currency" => "EUR",
      "status" => "BOOK",
      "raw" => %{}
    }

    payload =
      update_in(@payload, ["accounts", Access.at(0), "transactions"], &[undated | &1])

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, summary} = import_payload(scope, payload)
        assert summary.inserted == 2
        assert summary.skipped == 1
      end)

    assert log =~ "dropped 1 booking(s)"
    assert log =~ "booking_date"
    refute log =~ "9.99"
  end

  test "stores capital incomes from the imported bookings", %{scope: scope} do
    dividend = %{
      "external_id" => "div-1",
      "booking_date" => "2026-05-01",
      "value_date" => "2026-05-01",
      "amount" => "12.34",
      "currency" => "EUR",
      "payer" => "SAP SE",
      "purpose" => "Bardividende DE0007164600",
      "transaction_type" => "Gutschrift",
      "status" => "BOOK",
      "raw" => %{}
    }

    payload = put_in(@payload, ["accounts", Access.at(0), "transactions"], [dividend])

    assert {:ok, _summary} = import_payload(scope, payload)

    assert [%{kind: "dividend", isin: "DE0007164600", source: "fints"}] =
             CapitalIncomes.list_incomes(scope)

    assert {:ok, _summary} = import_payload(scope, payload)
    assert length(CapitalIncomes.list_incomes(scope)) == 1
  end

  test "keeps two identical bank bookings with distinct external ids", %{scope: scope} do
    transaction = %{
      "external_id" => "dup-1",
      "booking_date" => "2026-11-23",
      "value_date" => "2026-11-21",
      "amount" => "-10.00",
      "currency" => "EUR",
      "payee" => "ZAP SOLUTIONS EUROPE SP. Z. O.O.",
      "purpose" => "Sparplan",
      "status" => "BOOK",
      "raw" => %{}
    }

    payload =
      put_in(
        @payload,
        ["accounts", Access.at(0), "transactions"],
        [transaction, Map.put(transaction, "external_id", "dup-2")]
      )

    assert {:ok, summary} = import_payload(scope, payload)
    assert summary.inserted == 2

    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)
    assert count_transactions(account) == 2
  end

  describe "replaced bank references" do
    @zap %{
      "external_id" => "DL5C29KX1LYKF3YI/1",
      "booking_date" => "2026-11-23",
      "value_date" => "2026-11-21",
      "amount" => "-10.00",
      "currency" => "EUR",
      "payee" => "ZAP SOLUTIONS EUROPE SP. Z. O.O.",
      "purpose" => "Sparplan",
      "status" => "BOOK",
      "raw" => %{}
    }

    defp with_transactions(transactions),
      do: put_in(@payload, ["accounts", Access.at(0), "transactions"], transactions)

    test "re-keys a booking the bank delivers again under a new reference", %{scope: scope} do
      # Real case: comdirect swapped the reference of a booking overnight.
      assert {:ok, _} = import_payload(scope, with_transactions([@zap]))
      account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)

      Repo.update_all(from(t in Transaction, where: t.account_id == ^account.id),
        set: [notes: "Sparplan"]
      )

      renamed = Map.put(@zap, "external_id", "CP5C29KX3GVLC3XO/1")
      assert {:ok, summary} = import_payload(scope, with_transactions([renamed]))

      assert summary.inserted == 0
      assert [row] = Repo.all(from(t in Transaction, where: t.account_id == ^account.id))
      assert row.external_id == "CP5C29KX3GVLC3XO/1"
      assert row.notes == "Sparplan"
    end

    test "keeps an earlier booking whose reference the bank still delivers", %{scope: scope} do
      # A second identical booking arriving later is genuine, not a re-key.
      assert {:ok, _} = import_payload(scope, with_transactions([@zap]))

      second = Map.put(@zap, "external_id", "CP5C29KX3GVLC3XO/1")
      assert {:ok, summary} = import_payload(scope, with_transactions([@zap, second]))

      assert summary.inserted == 1
      account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)
      assert count_transactions(account) == 2
    end

    test "does not re-key a row imported from MoneyMoney", %{scope: scope} do
      assert {:ok, _} = import_payload(scope, with_transactions([@zap]))
      account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)

      Repo.update_all(from(t in Transaction, where: t.account_id == ^account.id),
        set: [external_id: "moneymoney:4711"]
      )

      assert {:ok, summary} = import_payload(scope, with_transactions([@zap]))

      assert summary.inserted == 1
      assert count_transactions(account) == 2
    end
  end

  test "adopts a matching CSV row instead of duplicating it", %{scope: scope} do
    assert {:ok, _summary} = import_payload(scope, @payload)
    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)

    # Remove the provider id so the row looks like a CSV import.
    Repo.update_all(
      from(t in Transaction, where: t.external_id == "e2e-1"),
      set: [external_id: nil, notes: "vom CSV-Import"]
    )

    assert {:ok, summary} = import_payload(scope, @payload)
    assert summary.adopted == 1
    assert count_transactions(account) == 2

    adopted = Repo.get_by!(Transaction, account_id: account.id, external_id: "e2e-1")
    assert adopted.notes == "vom CSV-Import"
  end

  test "replaces pending rows when the payload contains the complete pending list", %{
    scope: scope
  } do
    pending = %{
      "external_id" => "pending-1",
      "booking_date" => "2026-11-09",
      "value_date" => "2026-11-09",
      "amount" => "-12.34",
      "currency" => "EUR",
      "payee" => "REWE",
      "purpose" => "Wocheneinkauf",
      "status" => "PDNG",
      "raw" => %{}
    }

    payload =
      @payload
      |> put_in(["accounts", Access.at(0), "pending_complete"], true)
      |> put_in(["accounts", Access.at(0), "transactions"], [pending])

    assert {:ok, summary} = import_payload(scope, payload)
    assert summary.inserted == 1

    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)
    assert count_transactions(account) == 1

    booked =
      pending
      |> Map.put("external_id", "booked-1")
      |> Map.put("status", "BOOK")

    payload = put_in(payload, ["accounts", Access.at(0), "transactions"], [booked])

    assert {:ok, _summary} = import_payload(scope, payload)
    assert count_transactions(account) == 1

    transaction = Repo.get_by!(Transaction, account_id: account.id)
    assert transaction.external_id == "booked-1"
    assert transaction.status == "BOOK"
  end

  test "rejects an invalid payload", %{scope: scope} do
    assert {:error, :invalid_payload} = import_payload(scope, %{})
    assert {:error, :invalid_payload} = import_payload(scope, %{"accounts" => "nope"})
  end

  test "imports a credit card account without an IBAN", %{scope: scope} do
    payload = %{
      "bank" => "dkb",
      "bank_name" => "DKB",
      "blz" => "12030000",
      "fetched_at" => "2026-11-10T09:00:00Z",
      "accounts" => [
        %{
          "kind" => "credit_card",
          "type" => 50,
          "type_label" => "Kreditkarte",
          "iban" => nil,
          "accountnumber" => "493****3227",
          "subaccount" => "121==",
          "blz" => "12030000",
          "currency" => "EUR",
          "balance" => %{"amount" => "-250.00", "currency" => "EUR", "date" => "2026-11-10"},
          "transactions" => [
            %{
              "external_id" => "cc-1",
              "booking_date" => "2026-11-09",
              "value_date" => "2026-11-09",
              "amount" => "-12.34",
              "currency" => "EUR",
              "payee" => "REWE",
              "payer" => nil,
              "iban" => nil,
              "purpose" => "Kartenzahlung",
              "status" => "BOOK",
              "raw" => %{}
            }
          ]
        }
      ]
    }

    assert {:ok, summary} = import_payload(scope, payload)
    assert summary.accounts == 1

    account = Repo.get_by!(Account, user_id: scope.user.id, external_id: "493****3227")
    assert account.iban == nil
    assert account.type == "Kreditkarte"
    assert Decimal.equal?(account.balance, Decimal.new("-250.00"))
    assert count_transactions(account) == 1
  end

  test "imports a depot with its holdings", %{scope: scope} do
    payload = %{
      "bank" => "dkb",
      "bank_name" => "DKB",
      "blz" => "12030000",
      "fetched_at" => "2026-11-10T09:00:00Z",
      "accounts" => [
        %{
          "kind" => "depot",
          "type" => 30,
          "type_label" => "Wertpapierdepot",
          "iban" => nil,
          "accountnumber" => "123456789",
          "blz" => "12030000",
          "product_name" => "Depot",
          "holdings" => [
            %{
              "isin" => "DE0001234567",
              "name" => "Muster ETF",
              "quantity" => "16.8211",
              "price" => "38.82",
              "currency" => "EUR",
              "market_value" => "653.00",
              "valuation_date" => "2026-11-10",
              "acquisition_price" => "23.9683"
            }
          ]
        }
      ]
    }

    assert {:ok, summary} = import_payload(scope, payload)
    assert summary.depots == 1
    assert summary.holdings == 1

    depot = Repo.get_by!(Depot, user_id: scope.user.id, external_id: "fints:123456789")
    assert depot.name =~ "DKB"
    assert depot.bank == "DKB"

    assert [holding] = Repo.all(from(h in Holding, where: h.depot_id == ^depot.id))
    assert holding.isin == "DE0001234567"
    assert holding.name == "Muster ETF"
    assert holding.currency == "EUR"
    assert Decimal.equal?(holding.quantity, Decimal.new("16.8211"))
    assert Decimal.equal?(holding.current_price, Decimal.new("38.82"))
    assert Decimal.equal?(holding.purchase_price, Decimal.new("23.9683"))
    assert Decimal.equal?(holding.fx_rate_eur, Decimal.new(1))
    assert holding.price_updated_at == ~U[2026-11-10 00:00:00Z]
  end

  test "replaces depot holdings on a second import", %{scope: scope} do
    payload = %{
      "bank_name" => "DKB",
      "blz" => "12030000",
      "accounts" => [
        %{
          "kind" => "depot",
          "type" => 30,
          "accountnumber" => "123456789",
          "holdings" => [
            %{
              "isin" => "DE0001234567",
              "name" => "Muster ETF",
              "quantity" => "10",
              "price" => "40.00",
              "currency" => "EUR",
              "valuation_date" => "2026-11-10"
            }
          ]
        }
      ]
    }

    assert {:ok, _summary} = import_payload(scope, payload)

    payload =
      put_in(payload, ["accounts", Access.at(0), "holdings", Access.at(0), "quantity"], "12")

    assert {:ok, summary} = import_payload(scope, payload)
    assert summary.holdings == 1

    depot = Repo.get_by!(Depot, user_id: scope.user.id, external_id: "fints:123456789")
    assert [holding] = Repo.all(from(h in Holding, where: h.depot_id == ^depot.id))
    assert Decimal.equal?(holding.quantity, Decimal.new("12"))
  end

  test "keeps notes and tags when re-importing an adopted row", %{scope: scope} do
    assert {:ok, _summary} = import_payload(scope, @payload)
    account = Repo.get_by!(Account, user_id: scope.user.id, iban: @iban)

    Repo.delete_all(from(t in Transaction, where: t.external_id == "e2e-1"))

    transaction =
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-11-09],
        value_date: ~D[2026-11-09],
        amount: "-12.34",
        payee: "REWE",
        purpose: "Wocheneinkauf",
        notes: "privat",
        tags: ["haushalt"]
      })

    assert {:ok, summary} = import_payload(scope, @payload)
    assert summary.adopted == 1

    adopted = Repo.get!(Transaction, transaction.id)
    assert adopted.notes == "privat"
    assert adopted.tags == ["haushalt"]
    assert adopted.external_id == "e2e-1"
  end
end
