defmodule FinTS.StandingOrders do
  @moduledoc """
  Reads the SEPA standing orders held at the bank with `HKCDB`.

  The bank answers with one `HICDB` segment per standing order: a pain.001
  message with the payment and a data element group with the schedule (first
  execution date, time unit `M`/`W`, interval, execution day and optional last
  execution date). Long lists are paged by touchdown point. The request may
  ask for a TAN; `:on_challenge` answers it like the other FinTS jobs.
  """

  alias FinTS.{Dialog, Params, Quirks, Segments}

  @type standing_order :: %{
          order_id: String.t() | nil,
          account_iban: String.t(),
          creditor_name: String.t() | nil,
          creditor_iban: String.t() | nil,
          creditor_bic: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t(),
          remittance: String.t() | nil,
          end_to_end_id: String.t() | nil,
          first_date: Date.t() | nil,
          time_unit: String.t() | nil,
          interval: pos_integer() | nil,
          execution_day: pos_integer() | nil,
          last_date: Date.t() | nil
        }

  @pain_prefix "urn:iso:std:iso:20022:tech:xsd:"

  @doc """
  Fetches the standing orders of every account with an IBAN that may use
  `HKCDB` according to BPD and UPD.

  Returns a map of account IBAN to its standing orders. Options:

    * `:on_challenge` – callback for PIN/TAN challenges
    * `:bics` – map of bank code to BIC, see `FinTS.Quirks.bic/2`
  """
  @spec fetch(Dialog.session(), keyword()) ::
          {:ok, %{String.t() => [standing_order()]}, Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def fetch(%Dialog{} = session, opts \\ []) do
    params = session.params || %Params{}

    case Params.command_version(params, "HKCDB", [1]) do
      {:ok, version} ->
        params.accounts
        |> List.wrap()
        |> Enum.filter(&(is_binary(&1.iban) and upd_allows?(&1)))
        |> Enum.reduce_while({:ok, %{}, session}, fn account, {:ok, acc, session} ->
          case fetch_account(session, account, version, opts) do
            {:ok, orders, session} -> {:cont, {:ok, Map.put(acc, account.iban, orders), session}}
            other -> {:halt, other}
          end
        end)

      :error ->
        {:error, :not_supported}
    end
  end

  defp fetch_account(session, account, version, opts) do
    fetch_page(session, account, version, nil, opts, [], 0)
  end

  defp fetch_page(session, account, version, touchdown, opts, acc, page) do
    if page > 100 do
      {:error, :too_many_standing_order_pages}
    else
      segment = hkcdb(version, account, touchdown, session.params, opts[:bics])

      with {:ok, segments, session} <-
             Dialog.request_with_tan(session, [segment], "HKCDB", opts[:on_challenge]),
           {:ok, orders} <- parse(segments, account.iban) do
        case touchdown(segments) do
          next when is_binary(next) and next != touchdown ->
            fetch_page(session, account, version, next, opts, acc ++ orders, page + 1)

          _done ->
            {:ok, acc ++ orders, session}
        end
      end
    end
  end

  defp hkcdb(version, account, touchdown, params, bics) do
    %{
      type: "HKCDB",
      number: 99,
      version: version,
      fields: %{
        account: %{iban: account.iban, bic: Quirks.bic(account.bank_code, bics)},
        supported_sepa_messages: supported_messages(params),
        touchdown_point: touchdown
      }
    }
  end

  defp supported_messages(params) do
    case Enum.filter(params.sepa_formats || [], &String.contains?(&1, "pain.001")) do
      [] -> nil
      formats -> %{sepa_descriptor: Enum.map(formats, &descriptor/1)}
    end
  end

  defp descriptor(@pain_prefix <> _version = urn), do: urn
  defp descriptor(version), do: @pain_prefix <> version

  defp upd_allows?(%{allowed_transactions: transactions}) do
    allowed =
      transactions
      |> List.wrap()
      |> Enum.map(&(&1[:transaction] || &1["transaction"]))
      |> Enum.reject(&is_nil/1)

    allowed == [] or "HKCDB" in allowed
  end

  defp upd_allows?(_account), do: true

  ## Parsing

  @doc """
  Parses the `HICDB` segments of one response into standing orders of
  `account_iban`.
  """
  @spec parse([FinTS.segment()], String.t()) :: {:ok, [standing_order()]} | {:error, term()}
  def parse(segments, account_iban) do
    segments
    |> Enum.filter(&(segment_type(&1) == "HICDB"))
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

  # HICDB v1: account, SEPA descriptor, pain message, order id, schedule
  # details, followed by optional flags this client does not need.
  defp parse_segment(segment, account_iban) do
    with {:ok, %{elements: [_account, _descriptor, pain | rest]}} <- Segments.decode_raw(segment),
         {:ok, payment} <- parse_pain(binary(pain)) do
      {order_id, details} =
        case rest do
          [order_id, details | _flags] -> {text(order_id), details}
          [order_id] -> {text(order_id), nil}
          [] -> {nil, nil}
        end

      schedule = schedule(details)

      {:ok,
       payment
       |> Map.merge(schedule)
       |> Map.merge(%{
         order_id: order_id,
         account_iban: account_iban,
         first_date: schedule.first_date || payment.execution_date
       })
       |> Map.delete(:execution_date)}
    else
      {:error, reason} -> {:error, {:invalid_hicdb, reason}}
      _other -> {:error, {:invalid_hicdb, segment}}
    end
  end

  defp schedule(details) do
    case List.wrap(details) do
      [first, unit, interval, day | last] ->
        %{
          first_date: date(first),
          time_unit: text(unit),
          interval: integer(interval),
          execution_day: integer(day),
          last_date: last |> List.first() |> date()
        }

      _other ->
        %{first_date: nil, time_unit: nil, interval: nil, execution_day: nil, last_date: nil}
    end
  end

  @doc "Parses the payment of a standing order from its pain.001 message."
  @spec parse_pain(binary() | nil) :: {:ok, map()} | {:error, term()}
  def parse_pain(xml) when is_binary(xml) and xml != "" do
    {document, _rest} =
      :xmerl_scan.string(String.to_charlist(xml),
        quiet: true,
        encoding: :latin1,
        # Bank data never needs a DTD; refuse entities explicitly.
        allow_entities: false
      )

    nodes = all_elements(document)
    tx = Enum.find(nodes, &(name(&1) == "CdtTrfTxInf"))
    pmt_inf = Enum.find(nodes, &(name(&1) == "PmtInf"))
    amount = child(tx, ["Amt", "InstdAmt"])

    {:ok,
     %{
       creditor_name: text_at(tx, ["Cdtr", "Nm"]),
       creditor_iban: text_at(tx, ["CdtrAcct", "Id", "IBAN"]),
       creditor_bic:
         text_at(tx, ["CdtrAgt", "FinInstnId", "BICFI"]) ||
           text_at(tx, ["CdtrAgt", "FinInstnId", "BIC"]),
       amount: decimal(node_text(amount)),
       currency: attribute(amount, "Ccy") || "EUR",
       remittance: text_at(tx, ["RmtInf", "Ustrd"]),
       end_to_end_id: end_to_end_id(text_at(tx, ["PmtId", "EndToEndId"])),
       execution_date: execution_date(pmt_inf)
     }}
  rescue
    error -> {:error, {:xml, error}}
  catch
    kind, reason -> {:error, {:xml, kind, reason}}
  end

  def parse_pain(_xml), do: {:error, :missing_pain}

  # pain.001.001.03 has the date as text, .09 wraps it in `Dt` or `DtTm`.
  defp execution_date(pmt_inf) do
    node = child(pmt_inf, ["ReqdExctnDt"])

    (text_at(node, ["Dt"]) || node_text(node))
    |> iso_date()
    |> placeholder_date()
  end

  # The DK formats use 1999-01-01 as "no date".
  defp placeholder_date(~D[1999-01-01]), do: nil
  defp placeholder_date(date), do: date

  defp end_to_end_id("NOTPROVIDED"), do: nil
  defp end_to_end_id(value), do: value

  ## Wire helpers

  defp touchdown(segments) do
    Enum.find_value(segments, fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: "HIRMS", elements: elements}} ->
          Enum.find_value(elements, &touchdown_response/1)

        _other ->
          nil
      end
    end)
  end

  defp touchdown_response(["3040" | rest]) do
    case Enum.drop(rest, 2) do
      [point | _] when is_binary(point) and point != "" -> point
      _other -> nil
    end
  end

  defp touchdown_response(_element), do: nil

  defp binary({:binary, data}), do: data
  defp binary(data) when is_binary(data), do: data
  defp binary(_other), do: nil

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _other -> nil
    end
  end

  defp integer(_value), do: nil

  defp date(<<year::binary-size(4), month::binary-size(2), day::binary-size(2)>>),
    do: iso_date("#{year}-#{month}-#{day}")

  defp date(_value), do: nil

  defp iso_date(value) when is_binary(value) do
    case Date.from_iso8601(String.slice(value, 0, 10)) do
      {:ok, date} -> date
      _error -> nil
    end
  end

  defp iso_date(_value), do: nil

  defp decimal(nil), do: nil

  defp decimal(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> decimal
      _other -> nil
    end
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil

  ## XML helpers

  defp all_elements({:xmlElement, _, _, _, _, _, _, _, content, _, _, _} = element) do
    [element | Enum.flat_map(content, &all_elements/1)]
  end

  defp all_elements(_node), do: []

  defp child(node, []), do: node
  defp child(nil, _path), do: nil

  defp child({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}, [first | rest]) do
    content
    |> Enum.find(&(name(&1) == first))
    |> child(rest)
  end

  defp child(_node, _path), do: nil

  defp text_at(node, path), do: node |> child(path) |> node_text()

  defp node_text({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    content
    |> Enum.flat_map(fn
      {:xmlText, _, _, _, value, _} -> [value]
      _other -> []
    end)
    |> List.to_string()
    |> String.trim()
    |> text()
  end

  defp node_text(_node), do: nil

  defp attribute({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}, wanted) do
    Enum.find_value(attributes, fn
      {:xmlAttribute, attribute, _, _, _, _, _, _, value, _} ->
        if local_name(attribute) == wanted, do: value |> List.to_string() |> text()

      _other ->
        nil
    end)
  end

  defp attribute(_node, _wanted), do: nil

  defp name({:xmlElement, name, _, _, _, _, _, _, _, _, _, _}), do: local_name(name)
  defp name(_node), do: nil

  defp local_name(name) when is_atom(name) do
    name |> Atom.to_string() |> String.split(":") |> List.last()
  end
end
