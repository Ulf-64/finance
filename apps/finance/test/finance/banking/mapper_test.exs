defmodule Finance.Banking.MapperTest do
  use ExUnit.Case, async: true

  alias Finance.Banking.Mapper

  @account %Finance.Account{id: 1, user_id: 2, currency: "EUR"}

  defp provider_transaction(overrides \\ %{}) do
    Map.merge(
      %{
        "entry_reference" => "5561990681",
        "transaction_amount" => %{"currency" => "EUR", "amount" => "-42.50"},
        "creditor" => %{"name" => "Rewe"},
        "creditor_account" => %{"iban" => "DE89370400440532013000"},
        "debtor" => %{"name" => "Max Mustermann"},
        "debtor_account" => %{"iban" => "DE00000000000000000000"},
        "remittance_information" => ["Wocheneinkauf", "Karte"],
        "bank_transaction_code" => %{"description" => "Kartenzahlung", "code" => "12"},
        "status" => "BOOK",
        "booking_date" => "2026-01-03",
        "value_date" => "2026-01-02"
      },
      overrides
    )
  end

  test "maps a booked debit to local transaction attrs" do
    attrs = Mapper.transaction_attrs(provider_transaction(), @account)

    assert attrs.user_id == 2
    assert attrs.account_id == 1
    assert attrs.external_id == "5561990681"
    assert attrs.booking_date == ~D[2026-01-03]
    assert attrs.value_date == ~D[2026-01-02]
    assert attrs.status == "BOOK"
    assert Decimal.equal?(attrs.amount, Decimal.new("-42.50"))
    assert attrs.currency == "EUR"
    assert attrs.payee == "Rewe"
    assert attrs.payer == "Max Mustermann"
    assert attrs.iban == "DE89370400440532013000"
    assert attrs.purpose == "Wocheneinkauf\nKarte"
    assert attrs.transaction_type == "Kartenzahlung"
  end

  test "maps a pending credit and picks the debtor IBAN" do
    attrs =
      Mapper.transaction_attrs(
        provider_transaction(%{
          "status" => "PDNG",
          "transaction_amount" => %{"currency" => "EUR", "amount" => "1500.00"}
        }),
        @account
      )

    assert attrs.status == "PDNG"
    assert Decimal.equal?(attrs.amount, Decimal.new("1500.00"))
    assert attrs.iban == "DE00000000000000000000"
  end

  test "signs unsigned amounts by the credit/debit indicator" do
    # Enable Banking (e.g. Wise, Trade Republic) sends positive amounts and
    # marks outgoing bookings with DBIT.
    debit =
      Mapper.transaction_attrs(
        provider_transaction(%{
          "credit_debit_indicator" => "DBIT",
          "transaction_amount" => %{"currency" => "EUR", "amount" => "10.00"}
        }),
        @account
      )

    credit =
      Mapper.transaction_attrs(
        provider_transaction(%{
          "credit_debit_indicator" => "CRDT",
          "transaction_amount" => %{"currency" => "EUR", "amount" => "20.00"}
        }),
        @account
      )

    assert Decimal.equal?(debit.amount, Decimal.new("-10.00"))
    assert debit.iban == "DE89370400440532013000"
    assert Decimal.equal?(credit.amount, Decimal.new("20.00"))
    assert credit.iban == "DE00000000000000000000"
  end

  test "keeps an already negative amount marked as debit" do
    attrs =
      Mapper.transaction_attrs(
        provider_transaction(%{"credit_debit_indicator" => "DBIT"}),
        @account
      )

    assert Decimal.equal?(attrs.amount, Decimal.new("-42.50"))
  end

  test "maps foreign-currency exchange details" do
    attrs =
      Mapper.transaction_attrs(
        provider_transaction(%{
          "exchange_rate" => %{
            "exchange_rate" => "1.10",
            "instructed_amount" => %{"currency" => "USD", "amount" => "100.00"}
          }
        }),
        @account
      )

    assert attrs.original_currency == "USD"
    assert Decimal.equal?(attrs.original_amount, Decimal.new("100.00"))
    assert Decimal.equal?(attrs.exchange_rate, Decimal.new("1.10"))
  end

  test "derives a stable external id when the provider omits references" do
    tx = provider_transaction(%{"entry_reference" => nil, "transaction_id" => nil})

    first = Mapper.transaction_attrs(tx, @account).external_id
    second = Mapper.transaction_attrs(tx, @account).external_id

    assert first == second
    assert String.length(first) == 64
  end

  test "skips a transaction without an amount or booking date" do
    attrs =
      Mapper.transaction_attrs(
        provider_transaction(%{"transaction_amount" => nil, "booking_date" => nil}),
        @account
      )

    assert is_nil(attrs.amount)
    assert is_nil(attrs.booking_date)
  end

  test "selects booked and available balances by type" do
    balances =
      Mapper.balances(%{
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

    assert Decimal.equal?(balances.booked, Decimal.new("1234.56"))
    assert Decimal.equal?(balances.available, Decimal.new("500.00"))
    assert balances.currency == "EUR"
  end

  test "returns nil balances for an empty response" do
    assert %{booked: nil, available: nil, currency: nil} = Mapper.balances(%{"balances" => []})
  end
end
