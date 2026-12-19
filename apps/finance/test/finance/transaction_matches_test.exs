defmodule Finance.TransactionMatchesTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.AccountsFixtures
  alias Finance.Repo
  alias Finance.TransactionMatch
  alias Finance.Transactions

  defp booking(scope, date, amount, attrs \\ %{}) do
    transaction_fixture(
      scope,
      Map.merge(
        %{
          booking_date: date,
          value_date: date,
          amount: amount,
          payee: "Amazon",
          payer: "Amazon",
          purpose: "purpose-#{System.unique_integer([:positive])}"
        },
        attrs
      )
    )
  end

  defp duplicate_pair(scope) do
    first = booking(scope, ~D[2026-05-01], "-50.00")
    second = booking(scope, ~D[2026-05-03], "-50.00")
    {first, second}
  end

  describe "list_match_candidates/2" do
    test "proposes a duplicate pair", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      assert %{duplicates: [candidate], refunds: []} =
               Transactions.list_match_candidates(scope)

      assert candidate.transaction.id == first.id
      assert candidate.match.id == second.id
    end

    test "proposes a refund pair", %{scope: scope} do
      expense = booking(scope, ~D[2026-05-01], "-100.00")
      refund = booking(scope, ~D[2026-05-10], "100.00")

      assert %{duplicates: [], refunds: [candidate]} =
               Transactions.list_match_candidates(scope)

      assert candidate.transaction.id == expense.id
      assert candidate.match.id == refund.id
    end

    test "respects the lookback window", %{scope: scope} do
      booking(scope, ~D[2020-01-01], "-50.00", %{payee: "Old", payer: "Old"})
      booking(scope, ~D[2020-01-02], "-50.00", %{payee: "Old", payer: "Old"})
      booking(scope, ~D[2026-05-01], "-10.00", %{payee: "New", payer: "New"})

      assert %{duplicates: [], refunds: []} = Transactions.list_match_candidates(scope)
    end

    test "is scoped to the user", %{scope: scope} do
      duplicate_pair(scope)
      other_scope = AccountsFixtures.user_scope_fixture()

      assert %{duplicates: [], refunds: []} = Transactions.list_match_candidates(other_scope)
    end
  end

  describe "confirm_match/2" do
    test "stores a confirmed pair in ascending id order", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      assert {:ok, match} =
               Transactions.confirm_match(scope, %{
                 transaction_id: second.id,
                 matched_transaction_id: first.id,
                 kind: "duplicate"
               })

      assert match.status == "confirmed"
      assert match.kind == "duplicate"
      assert match.transaction_id < match.matched_transaction_id
    end

    test "removes the pair from the candidates and lists it as confirmed", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      {:ok, _} =
        Transactions.confirm_match(scope, %{
          transaction_id: first.id,
          matched_transaction_id: second.id,
          kind: "duplicate"
        })

      assert %{duplicates: []} = Transactions.list_match_candidates(scope)
      assert [confirmed] = Transactions.list_confirmed_matches(scope)
      assert confirmed.transaction.id == first.id
      assert confirmed.matched_transaction.id == second.id
    end

    test "re-confirming a dismissed pair flips it back", %{scope: scope} do
      {first, second} = duplicate_pair(scope)
      attrs = %{transaction_id: first.id, matched_transaction_id: second.id, kind: "duplicate"}

      {:ok, _} = Transactions.dismiss_match(scope, attrs)
      {:ok, match} = Transactions.confirm_match(scope, attrs)

      assert match.status == "confirmed"
      assert Repo.aggregate(TransactionMatch, :count) == 1
    end

    test "rejects an unknown kind", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      assert {:error, :invalid_kind} =
               Transactions.confirm_match(scope, %{
                 transaction_id: first.id,
                 matched_transaction_id: second.id,
                 kind: "guess"
               })
    end

    test "rejects pairing a transaction with itself", %{scope: scope} do
      transaction = booking(scope, ~D[2026-05-01], "-50.00")

      assert {:error, :invalid_pair} =
               Transactions.confirm_match(scope, %{
                 transaction_id: transaction.id,
                 matched_transaction_id: transaction.id,
                 kind: "duplicate"
               })
    end

    test "rejects bookings of another user", %{scope: scope} do
      transaction = booking(scope, ~D[2026-05-01], "-50.00")
      other_scope = AccountsFixtures.user_scope_fixture()
      foreign = booking(other_scope, ~D[2026-05-01], "-50.00")

      assert {:error, :not_found} =
               Transactions.confirm_match(other_scope, %{
                 transaction_id: transaction.id,
                 matched_transaction_id: foreign.id,
                 kind: "duplicate"
               })
    end

    test "rejects split parents", %{scope: scope} do
      parent = booking(scope, ~D[2026-05-01], "-50.00")
      other = booking(scope, ~D[2026-05-01], "-50.00")

      Repo.update_all(from(t in Finance.Transaction, where: t.id == ^parent.id),
        set: [splitted: 1]
      )

      assert {:error, :not_found} =
               Transactions.confirm_match(scope, %{
                 transaction_id: parent.id,
                 matched_transaction_id: other.id,
                 kind: "duplicate"
               })
    end
  end

  describe "dismiss_match/2" do
    test "keeps the pair out of future candidates", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      {:ok, match} =
        Transactions.dismiss_match(scope, %{
          transaction_id: first.id,
          matched_transaction_id: second.id,
          kind: "duplicate"
        })

      assert match.status == "dismissed"
      assert %{duplicates: []} = Transactions.list_match_candidates(scope)
      assert Transactions.list_confirmed_matches(scope) == []
    end

    test "lets the next-best refund surface instead of hiding the refund", %{scope: scope} do
      older = booking(scope, ~D[2026-04-01], "-100.00")
      closer = booking(scope, ~D[2026-05-01], "-100.00")
      refund = booking(scope, ~D[2026-05-10], "100.00")

      {:ok, _} =
        Transactions.dismiss_match(scope, %{
          transaction_id: closer.id,
          matched_transaction_id: refund.id,
          kind: "refund"
        })

      assert %{refunds: [candidate]} = Transactions.list_match_candidates(scope)
      assert candidate.transaction.id == older.id
      assert candidate.match.id == refund.id
    end
  end

  describe "undo_match/2" do
    test "removes the decision so the pair is proposed again", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      {:ok, match} =
        Transactions.dismiss_match(scope, %{
          transaction_id: first.id,
          matched_transaction_id: second.id,
          kind: "duplicate"
        })

      assert :ok = Transactions.undo_match(scope, match.id)
      assert %{duplicates: [_]} = Transactions.list_match_candidates(scope)
    end

    test "is scoped to the user", %{scope: scope} do
      {first, second} = duplicate_pair(scope)

      {:ok, match} =
        Transactions.dismiss_match(scope, %{
          transaction_id: first.id,
          matched_transaction_id: second.id,
          kind: "duplicate"
        })

      other_scope = AccountsFixtures.user_scope_fixture()
      assert {:error, :not_found} = Transactions.undo_match(other_scope, match.id)
    end
  end
end
