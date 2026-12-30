defmodule FinTS.ScheduledTransfers do
  @moduledoc """
  Lists, changes and deletes scheduled SEPA transfers held at the bank.

  `list/3` reads them with `HKCSB`: one `HICSB` segment per order with the
  pain.001 message, the bank's order id and optional "deletable" and
  "changeable" flags. The execution date is the `ReqdExctnDt` of the pain.
  Long lists are paged by touchdown point (return code 3040).

  `delete/3` sends `HKCSL` with the order id. Per the FinTS specification
  only orders that appear in the list can be deleted, and the bank may check
  the order data against the id, so the order is passed as `list/3` returned
  it and its pain message goes back unchanged. The bank answers with return
  codes only (0010 marked for deletion, 0020 deleted); there is no response
  segment.

  `change/4` sends `HKCSA`: the complete order as it should be executed,
  in the pain schema the list returned, with the order id. It runs through
  `FinTS.Transfers.execute/3`, because banks require Verification of Payee
  for `HKCSA` just as for a new transfer.
  """

  alias FinTS.{Dialog, Params, Quirks, Segments, StandingOrders, Transfers}

  @type order :: %{
          order_id: String.t() | nil,
          account_iban: String.t(),
          creditor_name: String.t() | nil,
          creditor_iban: String.t() | nil,
          creditor_bic: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t(),
          remittance: String.t() | nil,
          end_to_end_id: String.t() | nil,
          execution_date: Date.t() | nil,
          deletable: boolean(),
          changeable: boolean(),
          sepa_descriptor: String.t(),
          pain: binary()
        }

  @pain_prefix "urn:iso:std:iso:20022:tech:xsd:"

  @doc """
  Lists the scheduled transfers of the account with `account_iban`.

  Options: `:on_challenge` answers a TAN request, `:bics` maps bank codes to
  BICs (see `FinTS.Quirks.bic/2`).
  """
  @spec list(Dialog.session(), String.t(), keyword()) ::
          {:ok, [order()], Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def list(%Dialog{} = session, account_iban, opts \\ []) do
    params = session.params || %Params{}

    with {:ok, version} <- version(params, "HKCSB"),
         {:ok, account} <- account(params, account_iban) do
      list_page(session, account, version, nil, opts, [], 0)
    end
  end

  @doc """
  Deletes one scheduled transfer, given as `list/3` returned it.

  Returns `{:ok, response_code, session}` with the bank's return code.
  Options as for `list/3`.
  """
  @spec delete(Dialog.session(), order(), keyword()) ::
          {:ok, String.t(), Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def delete(session, order, opts \\ [])

  def delete(%Dialog{}, %{order_id: nil}, _opts), do: {:error, :missing_order_id}
  def delete(%Dialog{}, %{deletable: false}, _opts), do: {:error, :not_deletable}

  def delete(%Dialog{} = session, %{order_id: order_id} = order, opts) do
    params = session.params || %Params{}

    with {:ok, version} <- version(params, "HKCSL"),
         {:ok, account} <- account(params, order.account_iban) do
      segment = %{
        type: "HKCSL",
        number: 99,
        version: version,
        fields: %{
          account: kti(account, opts[:bics]),
          sepa_descriptor: order.sepa_descriptor,
          sepa_pain_message: order.pain,
          order_id: order_id
        }
      }

      case Dialog.request_with_tan(session, [segment], "HKCSL", opts[:on_challenge]) do
        {:ok, segments, session} -> {:ok, success_code(segments), session}
        other -> other
      end
    end
  end

  @doc """
  Changes one scheduled transfer, given as `list/3` returned it.

  `changes` may set `:amount`, `:requested_execution_date` and
  `:remittance`; the payee stays. Returns what `FinTS.Transfers.execute/3`
  returns; `"bank_reference"` is the order id from `HICSA`, which may be a
  new one. Options as for `FinTS.Transfers.execute/3`.
  """
  @spec change(Dialog.session(), order(), map(), keyword()) ::
          {:ok, Transfers.result(), Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:vop, map(), Dialog.session()}
          | {:error, term()}
  def change(session, order, changes, opts \\ [])

  def change(%Dialog{}, %{order_id: nil}, _changes, _opts), do: {:error, :missing_order_id}
  def change(%Dialog{}, %{changeable: false}, _changes, _opts), do: {:error, :not_changeable}

  def change(%Dialog{} = session, order, changes, opts) do
    params = session.params || %Params{}

    with {:ok, _version} <- version(params, "HKCSA"),
         {:ok, _account} <- account(params, order.account_iban),
         {:ok, pain_version} <- pain_version(order.sepa_descriptor) do
      Transfers.execute(
        session,
        %{
          account_iban: order.account_iban,
          creditor_iban: order.creditor_iban,
          creditor_bic: order.creditor_bic,
          creditor_name: order.creditor_name,
          currency: order.currency,
          end_to_end_id: order.end_to_end_id,
          amount: Map.get(changes, :amount, order.amount),
          remittance: Map.get(changes, :remittance, order.remittance),
          requested_execution_date:
            Map.get(changes, :requested_execution_date, order.execution_date),
          version: pain_version,
          sepa_descriptor: order.sepa_descriptor,
          order_id: order.order_id
        },
        opts
      )
    end
  end

  # HKCSA must use the pain schema of the listed order.
  defp pain_version(descriptor) when is_binary(descriptor) do
    case Regex.run(~r/pain\.001\.\d{3}\.\d{2}/, descriptor) do
      [version] -> {:ok, version}
      nil -> {:error, {:unsupported_descriptor, descriptor}}
    end
  end

  defp pain_version(descriptor), do: {:error, {:unsupported_descriptor, descriptor}}

  defp version(params, type) do
    case Params.command_version(params, type, [1]) do
      {:ok, version} -> {:ok, version}
      :error -> {:error, :not_supported}
    end
  end

  defp account(params, iban) do
    case Enum.find(List.wrap(params.accounts), &(&1.iban == iban)) do
      nil -> {:error, :unknown_account}
      account -> {:ok, account}
    end
  end

  defp kti(account, bics), do: %{iban: account.iban, bic: Quirks.bic(account.bank_code, bics)}

  defp list_page(session, account, version, touchdown, opts, acc, page) do
    if page > 100 do
      {:error, :too_many_scheduled_transfer_pages}
    else
      segment = %{
        type: "HKCSB",
        number: 99,
        version: version,
        fields: %{
          account: kti(account, opts[:bics]),
          supported_sepa_messages: %{sepa_descriptor: descriptors(session.params)},
          touchdown_point: touchdown
        }
      }

      with {:ok, segments, session} <-
             Dialog.request_with_tan(session, [segment], "HKCSB", opts[:on_challenge]),
           {:ok, orders} <- parse(segments, account.iban) do
        next_page(
          session,
          account,
          version,
          touchdown,
          touchdown(segments),
          opts,
          {acc ++ orders, page}
        )
      end
    end
  end

  defp next_page(session, account, version, current, next, opts, {acc, page})
       when is_binary(next) and next != current,
       do: list_page(session, account, version, next, opts, acc, page + 1)

  defp next_page(session, _account, _version, _current, _next, _opts, {acc, _page}),
    do: {:ok, acc, session}

  # HKCSB requires the pain.001 formats the client understands.
  defp descriptors(params) do
    case Enum.filter((params && params.sepa_formats) || [], &String.contains?(&1, "pain.001")) do
      [] -> [@pain_prefix <> "pain.001.001.09"]
      formats -> Enum.map(formats, &descriptor/1)
    end
  end

  defp descriptor(@pain_prefix <> _version = urn), do: urn
  defp descriptor(version), do: @pain_prefix <> version

  ## Parsing

  @doc "Parses the `HICSB` segments of one response into orders of `account_iban`."
  @spec parse([FinTS.segment()], String.t()) :: {:ok, [order()]} | {:error, term()}
  def parse(segments, account_iban) do
    segments
    |> Enum.filter(&match?({:ok, %{type: "HICSB"}}, Segments.decode_raw(&1)))
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case parse_segment(segment, account_iban) do
        {:ok, order} -> {:cont, {:ok, [order | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, orders} -> {:ok, Enum.reverse(orders)}
      error -> error
    end
  end

  # HICSB v1: account, SEPA descriptor, pain message, order id, deletable,
  # changeable. A missing flag means "yes".
  defp parse_segment(segment, account_iban) do
    with {:ok, %{elements: [_account, descriptor, pain | rest]}} <- Segments.decode_raw(segment),
         pain when is_binary(pain) <- binary(pain),
         {:ok, payment} <- StandingOrders.parse_pain(pain) do
      [order_id, deletable, changeable] = rest |> Enum.concat([nil, nil, nil]) |> Enum.take(3)

      {:ok,
       Map.merge(payment, %{
         order_id: text(order_id),
         account_iban: account_iban,
         deletable: flag(deletable),
         changeable: flag(changeable),
         sepa_descriptor: descriptor,
         pain: pain
       })}
    else
      {:error, reason} -> {:error, {:invalid_hicsb, reason}}
      _other -> {:error, {:invalid_hicsb, segment}}
    end
  end

  defp flag("N"), do: false
  defp flag(_value), do: true

  defp touchdown(segments) do
    Enum.find_value(segments, fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: "HIRMS", elements: elements}} ->
          Enum.find_value(elements, &touchdown_code/1)

        _other ->
          nil
      end
    end)
  end

  defp touchdown_code(["3040" | rest]) do
    case Enum.drop(rest, 2) do
      [point | _] when is_binary(point) and point != "" -> point
      _other -> nil
    end
  end

  defp touchdown_code(_element), do: nil

  # The first success code of the job (0010 marked, 0020 deleted).
  defp success_code(segments) do
    Enum.find_value(segments, "0020", fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: "HIRMS", elements: elements}} -> Enum.find_value(elements, &success/1)
        _other -> nil
      end
    end)
  end

  defp success([code | _]) when code in ["0010", "0020"], do: code
  defp success(_element), do: nil

  defp binary({:binary, data}), do: data
  defp binary(data) when is_binary(data), do: data
  defp binary(_other), do: nil

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil
end
