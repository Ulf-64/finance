defmodule Finance.Transactions.PaypalTransfer do
  @moduledoc """
  Pairs a PayPal direct debit on a bank account with the matching funding row
  on the PayPal account, so both can be booked as a transfer between own
  accounts and the purchase only counts once — on the PayPal account, with
  the merchant.

  PayPal's activity download and the bank statement share no reference, so
  the pair is found by amount and date:

    * the bank side is a debit with PayPal's SEPA creditor id,
    * the PayPal side is a "Bankgutschrift auf PayPal-Konto" row (see
      `Finance.Transactions.PaypalImporter`) of exactly the opposite amount,
    * the bank books it on the same day or up to 7 days after PayPal.

  Bookings already in the transfer category are taken, so two identical
  purchases pair one-to-one. A debit without a PayPal counterpart (CSV not
  imported yet) stays an ordinary booking.
  """

  import Ecto.Query

  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.TransactionGroup

  @creditor_id "LU96ZZZ0000000000000000058"
  @funding_type "Bankgutschrift auf PayPal-Konto"
  @window_days 7

  @doc "Name of the category both sides of a pair are moved to."
  def category, do: "Umbuchung"

  @doc """
  Returns the unpaired counterpart of a PayPal debit or funding row, or `nil`
  when `transaction` is neither or no counterpart exists. The candidate with
  the smallest date gap wins.
  """
  def counterpart(%Transaction{amount: %Decimal{}} = transaction) do
    cond do
      debit?(transaction) ->
        find(transaction, funding_query(), -@window_days, 0)

      funding?(transaction) ->
        find(transaction, debit_query(), 0, @window_days)

      true ->
        nil
    end
  end

  def counterpart(_transaction), do: nil

  defp debit?(transaction),
    do: transaction.creditor_id == @creditor_id and Decimal.negative?(transaction.amount)

  defp funding?(transaction),
    do: transaction.transaction_type == @funding_type and Decimal.positive?(transaction.amount)

  defp debit_query do
    from t in Transaction, where: t.creditor_id == @creditor_id and t.amount < 0
  end

  defp funding_query do
    from t in Transaction, where: t.transaction_type == @funding_type and t.amount > 0
  end

  # Amounts are compared as `Decimal` in Elixir: SQLite stores them with
  # numeric affinity, so an equality check in SQL is not reliable.
  defp find(transaction, query, from_offset, to_offset) do
    date = transaction.booking_date
    opposite = Decimal.negate(transaction.amount)

    query
    |> join(:left, [t], g in TransactionGroup, on: g.id == t.group_id)
    |> where(
      [t, g],
      t.user_id == ^transaction.user_id and t.id != ^transaction.id and t.splitted != 1 and
        t.booking_date >= ^Date.add(date, from_offset) and
        t.booking_date <= ^Date.add(date, to_offset) and
        (is_nil(g.id) or g.name != ^category())
    )
    |> Repo.all()
    |> Enum.filter(&Decimal.equal?(&1.amount, opposite))
    |> Enum.min_by(&abs(Date.diff(&1.booking_date, date)), fn -> nil end)
  end
end
