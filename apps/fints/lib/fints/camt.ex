defmodule FinTS.Camt do
  @moduledoc """
  Parser for camt.052/053 account reports.

  The parser is namespace-agnostic and handles both camt.052.001.02 and .08
  layouts. Booked and pending entries are returned as `FinTS.Transaction`
  structs; pending entries have `status: :pending`.
  """

  alias FinTS.Transaction

  @type transaction :: Transaction.t()

  @doc "Parses one camt document into booked transactions."
  @spec parse(binary()) :: {:ok, [transaction()]} | {:error, term()}
  def parse(xml) when is_binary(xml) do
    try do
      {document, _rest} =
        :xmerl_scan.string(String.to_charlist(xml),
          quiet: true,
          encoding: :latin1,
          # Bank data never needs a DTD; refuse entities explicitly instead of
          # relying on the OTP default (XXE, entity expansion).
          allow_entities: false
        )

      {:ok, parse_document(document)}
    rescue
      error -> {:error, {:xml, error}}
    catch
      kind, reason -> {:error, {:xml, kind, reason}}
    end
  end

  @doc "Like `parse/1`, but raises on malformed XML."
  @spec parse!(binary()) :: [transaction()]
  def parse!(xml) do
    case parse(xml) do
      {:ok, transactions} -> transactions
      {:error, reason} -> raise ArgumentError, "invalid camt document: #{inspect(reason)}"
    end
  end

  defp parse_document(document) do
    transactions =
      document
      |> all_elements()
      |> Enum.filter(&(name(&1) in ["Rpt", "Stmt"]))
      |> Enum.flat_map(fn report ->
        report
        |> children("Ntry")
        |> Enum.map(&parse_entry/1)
        |> Enum.reject(&is_nil/1)
      end)

    unique_external_ids(transactions)
  end

  # Two identical transfers on the same day may carry no bank reference. The
  # fallback id is content based and would collapse both entries into one row,
  # so give repeated ids an occurrence suffix inside the document.
  defp unique_external_ids(transactions) do
    {transactions, _seen} =
      Enum.map_reduce(transactions, %{}, fn transaction, seen ->
        id = transaction.external_id
        count = Map.get(seen, id, 0)

        transaction =
          if count == 0 do
            transaction
          else
            %{transaction | external_id: "#{id}/#{count + 1}"}
          end

        {transaction, Map.put(seen, id, count + 1)}
      end)

    transactions
  end

  defp parse_entry(entry) do
    status = text(entry, "Sts", "Cd") || text(entry, "Sts")
    details = child(entry, "NtryDtls", "TxDtls")
    amount_node = child(entry, "Amt") || detail_amount(details)

    with status when status in [nil, "BOOK", "PDNG"] <- status,
         amount_node when not is_nil(amount_node) <- amount_node,
         amount_text when is_binary(amount_text) <- node_text(amount_node) do
      outgoing? = credit_debit(entry, details) == "DBIT"
      amount = format_amount(amount_text, outgoing?)
      booking_date = date(text(entry, "BookgDt", "Dt") || text(entry, "BookgDt", "DtTm"))
      value_date = date(text(entry, "ValDt", "Dt") || text(entry, "ValDt", "DtTm"))
      parties = child(details, "RltdPties")
      remote_role = if outgoing?, do: "Cdtr", else: "Dbtr"
      remote_name = party_name(parties, remote_role)
      purpose = purpose(details)
      end_to_end = text(details, "Refs", "EndToEndId")
      end_to_end = if end_to_end == "NOTPROVIDED", do: nil, else: end_to_end
      reference = text(entry, "AcctSvcrRef") || text(entry, "NtryRef")
      booking_date = booking_date || value_date || Date.utc_today() |> Date.to_iso8601()
      value_date = value_date || booking_date

      # The id is derived from the text values so it stays stable across
      # versions; the struct carries the typed values.
      %Transaction{
        external_id: external_id(reference, booking_date, amount, remote_name, purpose),
        booking_date: to_date(booking_date) || Date.utc_today(),
        value_date: to_date(value_date),
        amount: Decimal.new(amount),
        currency: attribute(amount_node, "Ccy"),
        payee: if(outgoing?, do: remote_name),
        payer: if(outgoing?, do: nil, else: remote_name),
        iban: text(parties, "#{remote_role}Acct", "Id", "IBAN"),
        purpose: purpose,
        transaction_type: text(entry, "AddtlNtryInf") || text(details, "AddtlTxInf"),
        end_to_end_reference: end_to_end,
        customer_reference: nil,
        status: if(status == "PDNG", do: :pending, else: :booked),
        raw: %{
          "source" => "camt",
          "acct_svcr_ref" => text(entry, "AcctSvcrRef"),
          "entry_ref" => text(entry, "NtryRef"),
          "bank_transaction_code" => text(entry, "BkTxCd", "Prtry", "Cd")
        }
      }
    else
      _other -> nil
    end
  end

  defp detail_amount(details) do
    child(details, "AmtDtls", "TxAmt", "Amt") || child(details, "Amt")
  end

  defp credit_debit(entry, details) do
    text(entry, "CdtDbtInd") || text(details, "CdtDbtInd")
  end

  defp purpose(details) do
    details
    |> child("RmtInf")
    |> children("Ustrd")
    |> Enum.map(&node_text/1)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      lines -> Enum.join(lines, "\n")
    end
  end

  defp party_name(nil, _role), do: nil

  defp party_name(parties, role) do
    text(parties, role, "Pty", "Nm") || text(parties, role, "Nm")
  end

  defp external_id(reference, _booking_date, _amount, _name, _purpose)
       when is_binary(reference) and reference != "" do
    reference
  end

  defp external_id(_reference, booking_date, amount, name, purpose) do
    key = "#{booking_date}|#{amount}|#{name || ""}|#{purpose || ""}"

    "camt:" <>
      (:crypto.hash(:sha256, key)
       |> Base.encode16(case: :lower)
       |> String.slice(0, 16))
  end

  defp format_amount(text, outgoing?) do
    normalized =
      case String.split(String.trim(text), ".", parts: 2) do
        [whole, fraction] ->
          whole <> "." <> (fraction |> String.pad_trailing(2, "0") |> String.slice(0, 2))

        [whole] ->
          whole <> ".00"
      end

    if outgoing?, do: "-" <> normalized, else: normalized
  end

  defp to_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  defp to_date(_value), do: nil

  defp date(nil), do: nil

  defp date(value) when is_binary(value) do
    value |> String.slice(0, 10) |> empty_to_nil()
  end

  ## XML helpers

  defp all_elements({:xmlElement, _, _, _, _, _, _, _, content, _, _, _} = element) do
    [element | Enum.flat_map(content, &all_elements/1)]
  end

  defp all_elements(_node), do: []

  defp element_children({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    Enum.filter(content, &match?({:xmlElement, _, _, _, _, _, _, _, _, _, _, _}, &1))
  end

  defp element_children(_node), do: []

  defp children(nil, _name), do: []

  defp children(node, name) do
    node
    |> element_children()
    |> Enum.filter(&(name(&1) == name))
  end

  defp child(nil, _name), do: nil
  defp child(node, name), do: node |> children(name) |> List.first()

  defp child(nil, _first, _second), do: nil
  defp child(node, first, second), do: node |> child(first) |> child(second)

  defp child(nil, _first, _second, _third), do: nil

  defp child(node, first, second, third) do
    node |> child(first) |> child(second) |> child(third)
  end

  defp text(node, first), do: node |> child(first) |> node_text()
  defp text(node, first, second), do: node |> child(first, second) |> node_text()
  defp text(node, first, second, third), do: node |> child(first, second, third) |> node_text()

  defp node_text(nil), do: nil

  defp node_text({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    content
    |> Enum.flat_map(&text_content/1)
    |> List.to_string()
    |> String.trim()
    |> empty_to_nil()
  end

  defp node_text(_node), do: nil

  defp text_content({:xmlText, _, _, _, value, _}), do: [value]
  defp text_content(_node), do: []

  defp attribute(nil, _name), do: nil

  defp attribute({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}, name) do
    Enum.find_value(attributes, fn
      {:xmlAttribute, attribute_name, _, _, _, _, _, _, value, _} ->
        if local_name(attribute_name) == name, do: List.to_string(value) |> empty_to_nil()

      _other ->
        nil
    end)
  end

  defp name({:xmlElement, name, _, _, _, _, _, _, _, _, _, _}), do: local_name(name)
  defp name(_node), do: nil

  defp local_name(name) when is_atom(name) do
    name |> Atom.to_string() |> String.split(":") |> List.last()
  end

  defp empty_to_nil(""), do: nil
  defp empty_to_nil(value), do: value
end
