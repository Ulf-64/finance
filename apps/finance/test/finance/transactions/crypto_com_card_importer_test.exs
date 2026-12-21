defmodule Finance.Transactions.CryptoComCardImporterTest do
  use Finance.DataCase, async: false

  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions.Import

  @header "Timestamp (UTC),Transaction Description,Currency,Amount,To Currency,To Amount," <>
            "Native Currency,Native Amount,Native Amount (in USD),Transaction Kind,Transaction Hash"

  # Anonymized rows in the shape of a real card export (newest first): a
  # purchase, a top-up from the cash wallet, a purchase in a foreign currency,
  # a top-up paid with BTC, a refund and a purchase right after midnight in
  # Germany (still the previous day in UTC).
  @rows [
    "2026-03-30 13:34:40,Crv*Supermarkt Musterstr,EUR,-21.75,,,EUR,-21.75,-24.38,,",
    "2026-03-30 13:17:24,EUR -> EUR,EUR,50.0,EUR,50.0,EUR,50.0,56.06,,",
    "2026-03-20 08:00:00,Hotel Example,USD,-35.0,,,EUR,-30.18,-35.0,,",
    "2026-03-12 19:34:32,BTC -> EUR,EUR,190.0,BTC,0.021625,EUR,190.0,213.5,,",
    "2026-03-10 06:28:03,POS Signature Return International,EUR,6.95,,,EUR,6.95,7.8,,",
    "2026-03-01 23:30:00,Bar Mitternacht,EUR,-8.0,,,EUR,-8.0,-8.97,,"
  ]

  defp csv(rows), do: Enum.join([@header | rows], "\n") <> "\n"

  defp import(scope, account, rows) do
    Import.import(csv(rows), "karte_transactions_record_20260401_101010.csv",
      user_id: scope.user.id,
      account_id: account.id
    )
  end

  defp transactions(account) do
    Repo.all(from t in Transaction, where: t.account_id == ^account.id, order_by: t.id)
  end

  setup %{scope: scope} do
    {:ok, account} =
      Finance.Accounts.create_account(scope, %{
        "name" => "Crypto.com Visa",
        "type" => "Kreditkarte",
        "balance" => "0"
      })

    %{account: account}
  end

  test "imports every card row", %{scope: scope, account: account} do
    assert %{imported: 6, skipped: 0, errors: [], format: :crypto_com_card} =
             import(scope, account, @rows)
  end

  test "maps a card payment to the merchant", %{scope: scope, account: account} do
    import(scope, account, @rows)

    [payment | _] = transactions(account)
    assert payment.booking_date == ~D[2026-03-30]
    assert Decimal.equal?(payment.amount, Decimal.new("-21.75"))
    assert payment.currency == "EUR"
    assert payment.payee == "Crv*Supermarkt Musterstr"
    assert payment.purpose == "Crv*Supermarkt Musterstr"
    assert payment.transaction_type == "Kartenzahlung"
    assert payment.external_id == "crypto.com-card:2026-03-30T13:34:40:-21.75"
  end

  test "marks top-ups and refunds", %{scope: scope, account: account} do
    import(scope, account, @rows)

    [_payment, top_up, _foreign, btc, refund, _late] = transactions(account)

    assert top_up.transaction_type == "Aufladung"
    assert top_up.payee == nil
    assert top_up.purpose == "EUR -> EUR"

    assert btc.transaction_type == "Aufladung"
    assert btc.purpose == "BTC -> EUR\n0.021625 BTC"

    assert refund.transaction_type == "Erstattung"
    assert Decimal.equal?(refund.amount, Decimal.new("6.95"))
  end

  test "books a foreign purchase in the card currency", %{scope: scope, account: account} do
    import(scope, account, @rows)

    foreign = account |> transactions() |> Enum.at(2)
    assert Decimal.equal?(foreign.amount, Decimal.new("-30.18"))
    assert foreign.currency == "EUR"
    assert foreign.purpose == "Hotel Example\nOriginalbetrag -35.0 USD"
  end

  test "books on the German calendar day", %{scope: scope, account: account} do
    import(scope, account, @rows)

    late = account |> transactions() |> List.last()
    assert late.booking_date == ~D[2026-03-02]
  end

  test "skips known rows of an overlapping export", %{scope: scope, account: account} do
    import(scope, account, Enum.take(@rows, 3))

    assert %{imported: 3, skipped: 3} = import(scope, account, @rows)
    assert length(transactions(account)) == 6
  end

  test "keeps two equal purchases at different times", %{scope: scope, account: account} do
    rows = [
      "2026-03-30 13:34:40,Kaffee,EUR,-3.5,,,EUR,-3.5,-3.9,,",
      "2026-03-30 15:02:11,Kaffee,EUR,-3.5,,,EUR,-3.5,-3.9,,"
    ]

    assert %{imported: 2} = import(scope, account, rows)
  end

  test "reads the older export without a hash column", %{scope: scope, account: account} do
    content =
      "Timestamp (UTC),Transaction Description,Currency,Amount,To Currency,To Amount," <>
        "Native Currency,Native Amount,Native Amount (in USD),Transaction Kind\n" <>
        "2021-08-05 01:42:23,Versandhandel,EUR,-4.92,,,EUR,-4.92,-5.83,\n"

    assert %{imported: 1, errors: []} =
             Import.import(content, "card_transactions_record_20210806.csv",
               user_id: scope.user.id,
               account_id: account.id
             )
  end

  test "rejects rows of the crypto wallet export", %{scope: scope, account: account} do
    rows = ["2026-03-30 13:35:26,Card Cashback,CRO,1.49,,,EUR,0.65,0.72,referral_card_cashback,"]

    assert %{imported: 0, errors: [{2, reason}]} = import(scope, account, rows)
    assert reason =~ "keine Kartenbuchung"
  end
end
