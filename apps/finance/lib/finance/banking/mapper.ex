defmodule Finance.Banking.Mapper do
  @moduledoc """
  Maps Enable Banking (Berlin Group / NextGenPSD2) payloads to local attrs.

  Kept free of database access so the field mapping can be unit-tested against
  recorded provider payloads. The sync pipeline is responsible for persistence.
  """

  @doc """
  Picks the booked and available balance out of a `GET /balances` response.

  Banks disagree on which balance types they expose. Preference order:
  booked (`ITBD`, `CLBD`, `OPBD`, then `CLAV`), available (`ITAV`, `CLAV`,
  `OPAV`, `FWAV`). Falls back to the first balance when nothing matches.
  """
  def balances(%{"balances" => balances}) when is_list(balances) and balances != [] do
    booked =
      pick(balances, ["ITBD", "CLBD", "OPBD", "CLAV"]) ||
        List.first(balances)

    available =
      pick(balances, ["ITAV", "CLAV", "OPAV", "FWAV"]) ||
        booked

    {booked_amount, booked_currency} = balance_amount(booked)
    {available_amount, available_currency} = balance_amount(available)

    %{
      booked: booked_amount,
      available: available_amount,
      currency: available_currency || booked_currency
    }
  end

  def balances(_), do: %{booked: nil, available: nil, currency: nil}

  @doc """
  Maps one provider transaction to attrs for `Finance.Transaction`.

  `external_id` prefers the provider's stable identifiers and falls back to a
  deterministic hash so a repeated sync can never duplicate a booking.
  """
  def transaction_attrs(tx, %Finance.Account{} = account) when is_map(tx) do
    amount = signed(decimal(get_in(tx, ["transaction_amount", "amount"])), tx)
    currency = get_in(tx, ["transaction_amount", "currency"]) || account.currency
    booking_date = date(tx["booking_date"]) || date(tx["transaction_date"])
    value_date = date(tx["value_date"])
    purpose = purpose(tx)
    payee = get_in(tx, ["creditor", "name"])
    payer = get_in(tx, ["debtor", "name"])
    {original_amount, original_currency, exchange_rate} = original_amount(tx, currency)

    %{
      user_id: account.user_id,
      account_id: account.id,
      external_id: external_id(tx, account, booking_date, amount, payee, payer, purpose),
      booking_date: booking_date,
      value_date: value_date,
      status: tx["status"],
      payer: payer,
      payee: payee,
      purpose: purpose,
      transaction_type:
        get_in(tx, ["bank_transaction_code", "description"]) ||
          get_in(tx, ["bank_transaction_code", "code"]),
      iban: counterparty_iban(tx, amount),
      amount: amount,
      creditor_id: tx["creditor_id"],
      mandate_reference: tx["mandate_id"],
      customer_reference: tx["reference_number"],
      end_to_end_reference: tx["end_to_end_id"],
      purpose_code: tx["purpose_code"],
      currency: currency,
      original_amount: original_amount,
      original_currency: original_currency,
      exchange_rate: exchange_rate,
      raw: tx
    }
  end

  ## Balances

  defp pick(balances, types) do
    Enum.find(balances, fn balance -> balance["balance_type"] in types end)
  end

  defp balance_amount(nil), do: {nil, nil}

  defp balance_amount(%{"balance_amount" => %{"amount" => amount, "currency" => currency}}),
    do: {decimal(amount), currency}

  defp balance_amount(_), do: {nil, nil}

  ## Transaction fields

  defp purpose(tx) do
    value =
      case tx["remittance_information"] do
        list when is_list(list) ->
          list
          |> Enum.filter(&is_binary/1)
          |> Enum.join("\n")

        text when is_binary(text) ->
          text

        _ ->
          tx["remittance_information_unstructured"]
      end

    blank_to_nil(value)
  end

  defp counterparty_iban(tx, %Decimal{} = amount) do
    creditor = get_in(tx, ["creditor_account", "iban"])
    debtor = get_in(tx, ["debtor_account", "iban"])

    if Decimal.negative?(amount), do: creditor || debtor, else: debtor || creditor
  end

  defp counterparty_iban(tx, _amount) do
    get_in(tx, ["creditor_account", "iban"]) || get_in(tx, ["debtor_account", "iban"])
  end

  defp original_amount(tx, currency) do
    case tx["exchange_rate"] do
      %{} = exchange ->
        instructed = exchange["instructed_amount"] || %{}
        original_currency = instructed["currency"]
        original_amount = decimal(instructed["amount"])
        rate = decimal(exchange["exchange_rate"])

        if original_currency && original_currency != currency do
          {original_amount, original_currency, rate}
        else
          {nil, nil, rate}
        end

      _ ->
        {nil, nil, nil}
    end
  end

  defp external_id(tx, account, booking_date, amount, payee, payer, purpose) do
    blank_to_nil(tx["entry_reference"]) ||
      blank_to_nil(tx["transaction_id"]) ||
      stable_hash([
        account.id,
        booking_date,
        amount,
        payee,
        payer,
        purpose
      ])
  end

  defp stable_hash(parts) do
    parts
    |> Enum.map(&stringify/1)
    |> Enum.join("|")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp stringify(nil), do: ""
  defp stringify(%Date{} = date), do: Date.to_iso8601(date)
  defp stringify(%Decimal{} = decimal), do: Decimal.to_string(decimal, :normal)
  defp stringify(value), do: to_string(value)

  # Many banks send unsigned amounts and mark the direction with
  # `credit_debit_indicator`; an already signed amount is kept as it is.
  defp signed(%Decimal{} = amount, %{"credit_debit_indicator" => "DBIT"}),
    do: Decimal.negate(Decimal.abs(amount))

  defp signed(%Decimal{} = amount, %{"credit_debit_indicator" => "CRDT"}),
    do: Decimal.abs(amount)

  defp signed(amount, _tx), do: amount

  ## Scalars

  defp decimal(nil), do: nil

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {%Decimal{} = decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp decimal(%Decimal{} = decimal), do: decimal

  defp date(nil), do: nil

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil
end
