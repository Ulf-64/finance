defmodule FinTS.Sync do
  @moduledoc """
  Fetches balances and transactions for the accounts of a session.

  `fetch/2` sends `HKSAL v5` (v6 where the bank offers only that) per
  account and then either `HKCAZ v1` (camt) or `HKKAZ` (MT940), depending on
  UPD/BPD. Both requests include `HKTAN` process
  4. TAN challenges are answered through `:on_challenge`; a decoupled challenge
  that is still pending is returned to the caller.

  The result is a list of account maps with `:balance` (`FinTS.Balance`) and
  `:transactions` (`FinTS.Transaction`).
  """

  alias FinTS.{Balance, Dialog, Params, Transaction, Transactions}

  @type account_result :: %{
          account: Params.account(),
          balance: Balance.t() | nil,
          transactions: [Transaction.t()]
        }

  @doc """
  Fetches all accounts with an IBAN (depots are out of scope).

  Options:

    * `:from`, `:to` – `Date` range, defaults to the last 90 days
    * `:on_challenge` – callback for PIN/TAN challenges
    * `:bics` – map of bank code to BIC (see `FinTS.Quirks.bic/2`)
  """
  @spec fetch(Dialog.session(), keyword()) ::
          {:ok, [account_result()], Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def fetch(%Dialog{} = session, opts \\ []) do
    from = Keyword.get(opts, :from, Date.add(Date.utc_today(), -90))
    to = Keyword.get(opts, :to, Date.utc_today())
    on_challenge = Keyword.get(opts, :on_challenge)
    bics = Keyword.get(opts, :bics)

    accounts =
      session.params
      |> then(&(&1 && &1.accounts))
      |> List.wrap()
      |> Enum.filter(&is_binary(&1.iban))

    result =
      Enum.reduce_while(accounts, {:ok, [], session}, fn account, {:ok, results, session} ->
        with {:ok, balance, session} <- balance(session, account, on_challenge),
             {:ok, transactions, session} <-
               transactions(session, account, from, to, on_challenge, bics) do
          {:cont,
           {:ok, [%{account: account, balance: balance, transactions: transactions} | results],
            session}}
        else
          {:tan, challenge, session} -> {:halt, {:tan, challenge, session}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, results, session} -> {:ok, Enum.reverse(results), session}
      other -> other
    end
  end

  @doc "Parses the `HISAL v5` segment of a response into a `FinTS.Balance`."
  @spec parse_balance([FinTS.segment()]) :: {:ok, Balance.t()} | {:error, term()}
  def parse_balance(segments) do
    case Enum.find(segments, &(segment_type(&1) == "HISAL")) do
      nil ->
        {:error, :missing_hisal}

      segment ->
        with {:ok, %{elements: elements}} <- FinTS.Segments.decode_raw(segment),
             [credit_debit, amount, currency, date | _rest] <- values(Enum.at(elements, 3)),
             {amount, ""} <- Decimal.parse(format_amount(amount, credit_debit)) do
          {:ok, %Balance{amount: amount, currency: text(currency), date: to_date(date)}}
        else
          _other -> {:error, {:invalid_hisal, segment}}
        end
    end
  end

  @doc "Parses the `HICAZ v1` segment of a response into camt transactions."
  @spec parse_transactions([FinTS.segment()]) ::
          {:ok, [Camt.transaction()]} | {:error, term()}
  def parse_transactions(segments), do: Transactions.parse_camt(segments)

  ## Requests

  defp balance(session, account, on_challenge) do
    with true <- is_binary(account.account_number),
         {:ok, version} <- balance_version(session) do
      hksal = %{
        type: "HKSAL",
        number: 99,
        version: version,
        fields: %{
          account: account2(account),
          all_accounts: false
        }
      }

      with {:ok, segments, session} <-
             Dialog.request_with_tan(session, [hksal], "HKSAL", on_challenge) do
        case parse_balance(segments) do
          {:ok, balance} -> {:ok, balance, session}
          error -> error
        end
      end
    else
      _no_balance -> {:ok, nil, session}
    end
  end

  # comdirect offers only HKSAL v5, DKB only v6 to v8; v5 and v6 have the same
  # fields. Without stored BPD versions v5 is used as before.
  defp balance_version(session) do
    Params.command_version(session.params || %Params{}, "HKSAL", [5, 6])
  end

  defp transactions(session, account, from, to, on_challenge, bics) do
    Transactions.fetch(session, account, from, to, on_challenge: on_challenge, bics: bics)
  end

  ## Parsing helpers

  defp account2(account) do
    %{
      account_number: account.account_number,
      subaccount_number: account.subaccount,
      country_identifier: account.bank_country,
      bank_code: account.bank_code
    }
  end

  defp format_amount(amount, credit_debit) do
    normalized =
      case String.split(String.trim(amount), ",", parts: 2) do
        [whole, fraction] ->
          whole <> "." <> (fraction |> String.pad_trailing(2, "0") |> String.slice(0, 2))

        [whole] ->
          whole <> ".00"
      end

    if credit_debit == "D", do: "-" <> normalized, else: normalized
  end

  defp to_date(<<year::binary-size(4), month::binary-size(2), day::binary-size(2)>>) do
    case Date.from_iso8601("#{year}-#{month}-#{day}") do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  defp to_date(_date), do: nil

  defp values(element) when is_binary(element), do: [element]
  defp values(element) when is_list(element), do: element
  defp values(_element), do: []

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
