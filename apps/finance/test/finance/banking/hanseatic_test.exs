defmodule Finance.Banking.HanseaticTest do
  use Finance.DataCase, async: false

  alias Finance.Account
  alias Finance.Banking
  alias Finance.Banking.BankConnection
  alias Finance.Repo
  alias Finance.Transaction

  @credit_card_number "1234567890123456"
  @savings_iban "DE02120300000000202051"

  describe "hanseatic_login/2 (stubbed source)" do
    test "returns an opaque session on success" do
      assert {:ok, session} = Banking.hanseatic_login("0123456789", "secret")
      assert is_map(session)
    end

    test "returns the source error for a failing login" do
      assert {:error, {:hanseatic, :token, :invalid_credentials}} =
               Banking.hanseatic_login("FAIL", "secret")
    end
  end

  describe "hanseatic_sync/3 (stubbed source)" do
    test "imports the accounts and bookings and records the connection", %{scope: scope} do
      {:ok, session} = Banking.hanseatic_login("0123456789", "secret")

      assert {:ok, summary} = Banking.hanseatic_sync(scope, session, nil)

      assert summary.accounts == 2
      assert summary.inserted == 3
      assert summary.updated == 0

      connection = Repo.get!(BankConnection, summary.connection_id)
      assert connection.provider == "hanseatic"
      assert connection.aspsp_name == "Hanseatic Bank"
      assert connection.institution_id == "20120700"
      assert connection.status == "active"
      assert connection.metadata["source"] == "hanseatic_web"

      card = Repo.get_by!(Account, user_id: scope.user.id, external_id: @credit_card_number)
      assert card.iban == nil
      assert card.bank == "Hanseatic Bank"
      assert card.type == "GenialCard"
      assert Decimal.equal?(card.balance, Decimal.new("-120.00"))
      assert count_transactions(card) == 2

      savings = Repo.get_by!(Account, user_id: scope.user.id, iban: @savings_iban)
      assert savings.external_id == @savings_iban
      assert savings.type == "Tagesgeld"
      assert Decimal.equal?(savings.balance, Decimal.new("5000.00"))
      assert count_transactions(savings) == 1

      debit = Repo.get_by!(Transaction, account_id: card.id, external_id: "HB-1")
      assert Decimal.equal?(debit.amount, Decimal.new("-20.00"))
      assert debit.payee == "REWE"
      assert debit.purpose == "Wocheneinkauf"
    end

    test "is idempotent on a second sync", %{scope: scope} do
      {:ok, session} = Banking.hanseatic_login("0123456789", "secret")

      assert {:ok, _summary} = Banking.hanseatic_sync(scope, session, nil)
      assert {:ok, summary} = Banking.hanseatic_sync(scope, session, nil)

      assert summary.inserted == 0
      assert summary.updated == 3

      card = Repo.get_by!(Account, user_id: scope.user.id, external_id: @credit_card_number)
      assert count_transactions(card) == 2
    end
  end

  defp count_transactions(account) do
    Repo.aggregate(from(t in Transaction, where: t.account_id == ^account.id), :count, :id)
  end
end
