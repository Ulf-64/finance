defmodule Finance.CapitalIncomesTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Accounts
  alias Finance.AccountsFixtures
  alias Finance.CapitalIncomes
  alias Finance.DepotsFixtures

  defp income(attrs) do
    Enum.into(attrs, %{
      kind: "interest",
      name: "Zinsen",
      received_on: ~D[2026-12-01],
      gross_eur: "1.82",
      tax_withheld_eur: "0.48",
      source: "trade_republic",
      external_id: "i1"
    })
  end

  defp account(scope, attrs \\ %{}) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Enum.into(attrs, %{"name" => "comdirect Giro", "bank" => "comdirect"})
      )

    account
  end

  test "a re-sync inserts nothing twice", %{scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    assert {:ok, 1} = CapitalIncomes.upsert_incomes(depot, [income([])])
    assert {:ok, 0} = CapitalIncomes.upsert_incomes(depot, [income([])])
    assert [%{external_id: "i1"}] = CapitalIncomes.list_incomes(scope)
  end

  test "one invalid income inserts nothing", %{scope: scope} do
    depot = DepotsFixtures.depot_fixture(scope)

    assert {:error, changeset} =
             CapitalIncomes.upsert_incomes(depot, [
               income(external_id: "ok"),
               income(external_id: "bad", kind: "bonus")
             ])

    assert "is invalid" in errors_on(changeset).kind
    assert CapitalIncomes.list_incomes(scope) == []
  end

  test "lists only the user's incomes", %{scope: scope} do
    other = AccountsFixtures.user_scope_fixture()
    {:ok, 1} = CapitalIncomes.upsert_incomes(DepotsFixtures.depot_fixture(other), [income([])])

    assert CapitalIncomes.list_incomes(scope) == []
  end

  describe "account bookings" do
    test "recognises dividends, distributions and interest", %{scope: scope} do
      account = account(scope)

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-01],
        amount: "100.00",
        payer: "SAP SE",
        purpose: "Dividende DE0007164600"
      })

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-06-01],
        amount: "50.00",
        payer: "iShares",
        purpose: "Ausschüttung IE00B4L5Y983"
      })

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-07-01],
        amount: "10.00",
        payer: "comdirect",
        purpose: "Habenzinsen"
      })

      # A debit interest booking never counts.
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-07-02],
        amount: "-20.00",
        payee: "comdirect",
        purpose: "Sollzinsen"
      })

      assert {:ok, 3} = CapitalIncomes.sync(scope)
      assert {:ok, 0} = CapitalIncomes.sync(scope)

      incomes = CapitalIncomes.list_incomes(scope)

      assert [
               %{kind: "dividend", isin: "DE0007164600", name: "SAP SE"},
               %{kind: "distribution", isin: "IE00B4L5Y983", name: "iShares"},
               %{kind: "interest", isin: nil, name: "Habenzinsen"}
             ] = incomes

      assert Enum.all?(incomes, &(&1.account_id == account.id))
      assert Enum.all?(incomes, &(&1.source == "comdirect"))
    end

    test "a rule tag selects the kind when the booking text does not", %{scope: scope} do
      account = account(scope)

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-08-01],
        amount: "75.00",
        payer: "Fondsgesellschaft",
        purpose: "Gutschrift",
        tags: ["steuer:ausschuettung"]
      })

      assert {:ok, 1} = CapitalIncomes.sync(scope)

      assert [%{kind: "distribution", name: "Fondsgesellschaft"}] =
               CapitalIncomes.list_incomes(scope)
    end

    test "links the income to the depot of the same bank", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect Depot", bank: "comdirect"})
      account = account(scope)

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-09-01],
        amount: "25.00",
        payer: "SAP SE",
        purpose: "Dividende DE0007164600"
      })

      assert {:ok, 1} = CapitalIncomes.sync(scope)

      assert [%{depot: %{id: depot_id}, account: %{id: account_id}}] =
               CapitalIncomes.list_incomes(scope)

      assert depot_id == depot.id
      assert account_id == account.id
    end

    test "does not count the same payment twice across sources", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect", bank: "comdirect"})
      account = account(scope)

      {:ok, 1} =
        CapitalIncomes.upsert_incomes(depot, [
          income(
            kind: "dividend",
            name: "SAP SE",
            isin: "DE0007164600",
            received_on: ~D[2026-05-01],
            gross_eur: "14.68",
            tax_withheld_eur: "2.34",
            external_id: "TR-DIVIDEND"
          )
        ])

      # The account only knows the net payout; the ISIN and date identify it.
      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-01],
        amount: "12.34",
        payer: "SAP SE",
        purpose: "Bardividende DE0007164600"
      })

      assert {:ok, 0} = CapitalIncomes.sync(scope)
      assert [%{source: "trade_republic", gross_eur: gross}] = CapitalIncomes.list_incomes(scope)
      assert Decimal.equal?(gross, "14.68")
    end

    test "the broker side skips a payment already stored from an account", %{scope: scope} do
      depot = DepotsFixtures.depot_fixture(scope, %{name: "comdirect", bank: "comdirect"})
      account = account(scope)

      transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-01],
        amount: "12.34",
        payer: "SAP SE",
        purpose: "Bardividende DE0007164600"
      })

      assert {:ok, 1} = CapitalIncomes.sync(scope)

      assert {:ok, 0} =
               CapitalIncomes.upsert_incomes(
                 depot,
                 [
                   income(
                     kind: "dividend",
                     name: "SAP SE",
                     isin: "DE0007164600",
                     received_on: ~D[2026-05-01],
                     gross_eur: "14.68",
                     tax_withheld_eur: "2.34",
                     external_id: "TR-DIVIDEND"
                   )
                 ],
                 dedupe: true
               )

      assert [%{source: "comdirect"}] = CapitalIncomes.list_incomes(scope)
    end
  end
end
