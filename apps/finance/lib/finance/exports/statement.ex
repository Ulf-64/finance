defmodule Finance.Exports.Statement do
  @moduledoc """
  Groups exported transactions into one bank statement per account, as needed
  by the account-statement formats (OFX, MT940, camt.053).

  Opening and closing balances come from the account's balance anchor via
  `Finance.Reports.balance_at/3`. They describe the account over the statement
  period — if the export was narrowed by search, category or similar filters,
  the listed transactions will not add up to the balance difference.

  Transactions without an account end up in a statement with `account: nil`,
  an opening balance of zero and their sum as closing balance.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Repo
  alias Finance.Reports
  alias Finance.Transaction

  defstruct [:account, :iban, :currency, :from, :to, :opening, :closing, transactions: []]

  @type t :: %__MODULE__{
          account: Account.t() | nil,
          iban: String.t() | nil,
          currency: String.t(),
          from: Date.t(),
          to: Date.t(),
          opening: Decimal.t(),
          closing: Decimal.t(),
          transactions: [Transaction.t()]
        }

  @doc """
  Builds one statement per account from `transactions`, sorted by booking date.

  `opts` may carry `:from_date` / `:to_date` (the export filter); they fix the
  statement period, otherwise it spans the first to the last booking date.
  """
  @spec build(Scope.t(), [Transaction.t()], keyword()) :: [t()]
  def build(%Scope{} = scope, transactions, opts \\ []) do
    transactions
    |> Enum.group_by(& &1.account_id)
    |> Enum.sort_by(fn {account_id, _} -> account_id || 0 end)
    |> Enum.map(fn {account_id, txs} -> statement(scope, account_id, txs, opts) end)
  end

  defp statement(scope, account_id, txs, opts) do
    txs = Enum.sort_by(txs, &{Date.to_gregorian_days(&1.booking_date), &1.id})
    from = opts[:from_date] || hd(txs).booking_date
    to = opts[:to_date] || List.last(txs).booking_date
    account = account_id && Repo.get_by!(Account, id: account_id, user_id: scope.user.id)
    {opening, closing} = balances(account, txs, from, to)

    %__MODULE__{
      account: account,
      iban: account && account.iban,
      currency: (account && account.currency) || "EUR",
      from: from,
      to: to,
      opening: opening,
      closing: closing,
      transactions: txs
    }
  end

  defp balances(nil, txs, _from, _to) do
    {Decimal.new(0), Enum.reduce(txs, Decimal.new(0), &Decimal.add(&1.amount, &2))}
  end

  defp balances(%Account{} = account, _txs, from, to) do
    all =
      Repo.all(
        from t in Transaction,
          where:
            t.account_id == ^account.id and t.splitted != 1 and
              fragment("coalesce(?, 'EUR')", t.currency) ==
                fragment("coalesce(?, 'EUR')", ^(account.currency || "EUR"))
      )

    {Reports.balance_at(account, all, Date.add(from, -1)), Reports.balance_at(account, all, to)}
  end

  @doc """
  Maps a transaction to its SWIFT transaction type code and the German
  business transaction code (GVC) used by MT940 and camt.053.
  """
  @spec type_codes(Transaction.t()) :: {String.t(), String.t()}
  def type_codes(%Transaction{} = t) do
    cond do
      direct_debit?(t) -> {"DDT", "105"}
      Decimal.negative?(t.amount) -> {"TRF", "177"}
      true -> {"TRF", "166"}
    end
  end

  @doc "True when the transaction is a SEPA direct debit."
  def direct_debit?(%Transaction{} = t) do
    Decimal.negative?(t.amount) and
      (is_binary(t.mandate_reference) or
         (is_binary(t.transaction_type) and t.transaction_type =~ ~r/lastschrift/i))
  end

  @doc """
  Name of the counterparty: the payee for outgoing, the payer for incoming
  money, falling back to the other field when empty.
  """
  @spec counterparty(Transaction.t()) :: String.t() | nil
  def counterparty(%Transaction{} = t) do
    if Decimal.negative?(t.amount), do: t.payee || t.payer, else: t.payer || t.payee
  end

  @doc "Absolute amount with two decimals, `.` as decimal mark."
  @spec abs_amount(Decimal.t()) :: String.t()
  def abs_amount(%Decimal{} = d),
    do: d |> Decimal.abs() |> Decimal.round(2) |> Decimal.to_string(:normal)
end
