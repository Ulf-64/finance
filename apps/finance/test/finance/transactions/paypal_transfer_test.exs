defmodule Finance.Transactions.PaypalTransferTest do
  use Finance.DataCase, async: false

  import Finance.TransactionsFixtures

  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions

  @paypal_creditor_id "LU96ZZZ0000000000000000058"

  # Bank side: the PayPal direct debit as DKB shows it.
  defp debit(scope, date, amount) do
    transaction_fixture(scope, %{
      booking_date: date,
      value_date: date,
      payer: nil,
      payee: "PayPal Europe S.a.r.l. et Cie S.C.A",
      purpose: "1054536083909/PP.5134.PP/. Shop AG, Ihr Einkauf bei Shop AG #{date}",
      transaction_type: "Lastschrift",
      creditor_id: @paypal_creditor_id,
      amount: amount
    })
  end

  # PayPal side: the funding row written by the PayPal CSV import.
  defp funding(scope, date, amount) do
    transaction_fixture(scope, %{
      booking_date: date,
      value_date: date,
      payer: nil,
      payee: nil,
      purpose: "Bestellung #{date} #{amount}",
      transaction_type: "Bankgutschrift auf PayPal-Konto",
      creditor_id: nil,
      amount: amount
    })
  end

  defp category(transaction) do
    Transaction
    |> Repo.get!(transaction.id)
    |> Repo.preload(:group)
    |> Map.get(:group)
    |> case do
      nil -> nil
      group -> group.name
    end
  end

  test "pairs the PayPal funding row with an existing bank debit", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-19], "-0.20")
    funding = funding(scope, ~D[2026-11-17], "0.20")

    assert :ok = Transactions.reclassify(funding)

    assert category(funding) == "Umbuchung"
    assert category(debit) == "Umbuchung"
  end

  test "pairs a bank debit that arrives after the PayPal import", %{scope: scope} do
    funding = funding(scope, ~D[2026-09-20], "30.69")
    Transactions.reclassify(funding)
    assert category(funding) == "Sonstiges"

    debit = debit(scope, ~D[2026-09-22], "-30.69")
    assert :ok = Transactions.reclassify(debit)

    assert category(debit) == "Umbuchung"
    assert category(funding) == "Umbuchung"
  end

  test "pairs two identical purchases one-to-one", %{scope: scope} do
    debit_a = debit(scope, ~D[2026-01-06], "-6.99")
    debit_b = debit(scope, ~D[2026-01-08], "-6.99")
    funding_a = funding(scope, ~D[2026-01-04], "6.99")
    funding_b = funding(scope, ~D[2026-01-07], "6.99")

    Transactions.reclassify(funding_a)
    Transactions.reclassify(funding_b)

    assert Enum.map([debit_a, debit_b, funding_a, funding_b], &category/1) ==
             ["Umbuchung", "Umbuchung", "Umbuchung", "Umbuchung"]
  end

  test "leaves a debit without PayPal counterpart to the rules", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-19], "-0.20")

    assert :ok = Transactions.reclassify(debit)
    assert category(debit) == "Sonstiges"
  end

  test "does not pair different amounts", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-19], "-42.69")
    funding = funding(scope, ~D[2026-11-17], "30.69")

    Transactions.reclassify(funding)

    assert category(funding) == "Sonstiges"
    assert category(debit) == nil
  end

  test "does not pair a bank debit more than 7 days after PayPal", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-25], "-0.20")
    funding = funding(scope, ~D[2026-11-17], "0.20")

    Transactions.reclassify(funding)

    assert category(funding) == "Sonstiges"
    assert category(debit) == nil
  end

  test "does not pair a bank debit booked before PayPal", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-16], "-0.20")
    funding = funding(scope, ~D[2026-11-17], "0.20")

    Transactions.reclassify(funding)

    assert category(debit) == nil
  end

  test "keeps a manually categorized counterpart", %{scope: scope} do
    debit = debit(scope, ~D[2026-11-19], "-0.20")
    {:ok, shopping} = Transactions.find_or_create_group(scope.user.id, "Shopping")
    {:ok, _} = Transactions.assign_group(debit, shopping, "manual")

    funding = funding(scope, ~D[2026-11-17], "0.20")
    Transactions.reclassify(funding)

    assert category(funding) == "Umbuchung"
    assert category(debit) == "Shopping"
  end
end
