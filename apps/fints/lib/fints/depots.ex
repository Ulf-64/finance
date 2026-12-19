defmodule FinTS.Depots do
  @moduledoc """
  Fetches securities account holdings with `HKWPD`/`HIWPD`.

  The bank returns the holdings as a SWIFT MT535-like binary (`data535`).
  `parse_holdings/1` extracts the fields this app needs: instrument name,
  ISIN/WKN, quantity or nominal, price, currency, cost basis and price
  timestamp.

  Only accounts that allow `HKWPD` are queried. If the bank disables the job
  in `HIPINS`, `fetch/2` returns `{:error, :not_supported}` without contacting
  the bank.
  """

  alias FinTS.{Dialog, Params}

  @type position :: %{
          name: String.t(),
          isin: String.t() | nil,
          wkn: String.t() | nil,
          type: String.t(),
          quantity: String.t(),
          nominal: String.t() | nil,
          current_price: String.t() | nil,
          currency: String.t(),
          purchase_price: String.t() | nil,
          price_updated_at: DateTime.t() | nil
        }

  @type depot :: %{
          account: Params.account(),
          external_id: String.t(),
          display_id: String.t(),
          positions: [position()]
        }

  @doc """
  Fetches the holdings of every depot account in the session.

  Options:

    * `:on_challenge` – callback for PIN/TAN challenges
  """
  @spec fetch(Dialog.session(), keyword()) ::
          {:ok, [depot()], Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def fetch(%Dialog{} = session, opts \\ []) do
    on_challenge = Keyword.get(opts, :on_challenge)

    with {:ok, version} <- command_version(session),
         {:ok, accounts} <- depot_accounts(session) do
      Enum.reduce_while(accounts, {:ok, [], session}, fn account, {:ok, depots, session} ->
        case fetch_depot(session, account, version, on_challenge) do
          {:ok, depot, session} -> {:cont, {:ok, [depot | depots], session}}
          {:tan, challenge, session} -> {:halt, {:tan, challenge, session}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, depots, session} -> {:ok, Enum.reverse(depots), session}
        other -> other
      end
    end
  end

  @doc """
  Parses the binary `HIWPD` holdings (`data535`) into positions.
  """
  @spec parse_holdings(binary()) :: [position()]
  def parse_holdings(binary) when is_binary(binary) do
    binary
    |> String.replace("\r\n", "\n")
    |> String.split(~r/\n(?=:20:)/)
    |> Enum.flat_map(&parse_block/1)
  end

  defp command_version(%Dialog{params: nil}), do: {:error, :missing_params}

  defp command_version(%Dialog{params: params}) do
    cond do
      map_size(params.jobs) > 0 and not Map.get(params.jobs, "HKWPD", false) ->
        {:error, :not_supported}

      true ->
        case Params.command_version(params, "HKWPD", [6, 5, 4]) do
          {:ok, version} -> {:ok, version}
          :error -> {:error, :not_supported}
        end
    end
  end

  defp depot_accounts(%Dialog{params: params}) do
    case Enum.filter(params.accounts, &depot_account?/1) do
      [] -> {:error, :no_depots}
      accounts -> {:ok, accounts}
    end
  end

  # The UPD lists the allowed transactions per account. Older parameter sets
  # may omit that list, so an account without IBAN and with "Depot" in its
  # product or subaccount name is accepted as well.
  defp depot_account?(account) do
    allowed =
      account
      |> Map.get(:allowed_transactions, [])
      |> List.wrap()
      |> Enum.map(&transaction_type/1)

    "HKWPD" in allowed or
      (is_nil(account.iban) and depot_label?(account.subaccount || account.product))
  end

  defp transaction_type(%{transaction: type}), do: type
  defp transaction_type(%{"transaction" => type}), do: type
  defp transaction_type(type) when is_binary(type), do: type
  defp transaction_type(_other), do: nil

  defp depot_label?(label) when is_binary(label) do
    String.contains?(String.downcase(label), "depot")
  end

  defp depot_label?(_label), do: false

  defp fetch_depot(session, account, version, on_challenge) do
    request = %{
      type: "HKWPD",
      number: 99,
      version: version,
      fields: %{
        account: account_fields(account, version),
        max_number_responses: 999
      }
    }

    with {:ok, segments, session} <-
           Dialog.request_with_tan(session, [request], "HKWPD", on_challenge) do
      case parse_response(segments) do
        {:ok, positions} ->
          {:ok,
           %{
             account: account,
             external_id: external_id(account),
             display_id: display_id(account),
             positions: positions
           }, session}

        error ->
          error
      end
    end
  end

  defp parse_response(segments) do
    case Enum.find(segments, &(segment_type(&1) == "HIWPD")) do
      nil ->
        {:error, :missing_hiwpd}

      segment ->
        {:ok, %{elements: elements}} = FinTS.Segments.decode_raw(segment)

        case Enum.find_value(elements, fn
               {:binary, binary} -> binary
               binary when is_binary(binary) -> binary
               _other -> nil
             end) do
          nil -> {:error, :invalid_hiwpd}
          binary -> {:ok, parse_holdings(binary)}
        end
    end
  end

  ## Account fields

  defp account_fields(account, 5) do
    %{
      account_number: account.account_number,
      subaccount_number: account.subaccount,
      country_identifier: account.bank_country,
      bank_code: account.bank_code
    }
  end

  defp account_fields(account, 6) do
    %{
      account_number: account.account_number,
      subaccount_number: account.subaccount,
      bank_identifier: %{
        country_identifier: account.bank_country || "280",
        bank_code: account.bank_code
      }
    }
  end

  defp external_id(account) do
    Enum.join(
      [account.bank_code, account.account_number, account.subaccount],
      ":"
    )
  end

  defp display_id(account) do
    account.subaccount || account.product || account.account_number || "Depot"
  end

  ## MT535 parsing

  defp parse_block(block) do
    ~r/:16R:FIN(.*?):16S:FIN/s
    |> Regex.scan(block)
    |> Enum.map(fn [_, body] -> body end)
    |> Enum.map(&parse_instrument/1)
    |> Enum.reject(&is_nil/1)
  end

  defp parse_instrument(body) do
    tags = tags(body)

    case instrument(tags) do
      nil ->
        nil

      instrument ->
        balance = balance(tags)
        price = price(tags)
        value = holding_value(tags)
        details = details(tags)

        quantity = quantity(balance)
        nominal = nominal(balance)
        currency = currency(tags, price, value, details)
        current_price = current_price(price, value, quantity)

        %{
          name: instrument.name,
          isin: instrument.isin,
          wkn: instrument.wkn,
          type: details.type,
          quantity: quantity,
          nominal: nominal,
          current_price: current_price,
          currency: currency,
          purchase_price: details.purchase_price,
          price_updated_at: price_timestamp(tags)
        }
    end
  end

  defp tags(body) do
    body
    |> String.split("\n")
    |> Enum.reduce([], fn line, acc ->
      case Regex.run(~r/^:([0-9]{2}[A-Z]?):(.*)$/, line) do
        [_, tag, value] ->
          [{tag, value} | acc]

        nil ->
          case acc do
            [{tag, value} | rest] -> [{tag, value <> "\n" <> line} | rest]
            [] -> []
          end
      end
    end)
    |> Enum.reverse()
  end

  defp tag(tags, name) do
    Enum.find_value(tags, fn
      {^name, value} -> value
      _other -> nil
    end)
  end

  defp instrument(tags) do
    case tag(tags, "35B") do
      nil ->
        nil

      value ->
        lines = String.split(value, "\n", trim: true)

        case lines do
          [] ->
            nil

          [first | rest] ->
            isin = regex_value(~r/ISIN\s+([A-Z0-9]{12})/, first)
            wkn = regex_value(~r/\/[A-Z]{2}\/([A-Z0-9]{6,12})/, value)
            name = instrument_name(rest)

            %{
              name: name || isin || wkn || "Wertpapier",
              isin: isin,
              wkn: wkn
            }
        end
    end
  end

  defp instrument_name(lines) do
    lines
    |> Enum.reject(&String.starts_with?(&1, "/"))
    |> Enum.join(" ")
    |> String.trim()
    |> case do
      "" -> nil
      name -> name
    end
  end

  defp balance(tags) do
    case tag(tags, "93B") do
      nil ->
        nil

      value ->
        cond do
          match = Regex.run(~r/(UNIT)\/\/([+\-]?[\d.,]+)/, value) ->
            [_, :unit, amount] = normalize_capture(match)
            {:unit, decimal(amount)}

          match = Regex.run(~r/(FAMT)\/\/([A-Z]{3})?([+\-]?[\d.,]+)/, value) ->
            [_, :nominal, _currency, amount] = normalize_capture(match)
            {:nominal, decimal(amount)}

          true ->
            nil
        end
    end
  end

  defp quantity({:unit, amount}), do: amount
  defp quantity({:nominal, amount}), do: amount
  defp quantity(_other), do: "0"

  defp nominal({:nominal, amount}), do: amount
  defp nominal(_other), do: nil

  defp price(tags) do
    value = tag(tags, "90A") || tag(tags, "90B")

    if is_binary(value) do
      cond do
        match = Regex.run(~r/PRCT\/([+\-]?[\d.,]+)/, value) ->
          [_, amount] = normalize_capture(match)
          {:percent, decimal(amount)}

        match = Regex.run(~r/\/\/[A-Z]{4}\/([A-Z]{3})([+\-]?[\d.,]+)/, value) ->
          [_, currency, amount] = normalize_capture(match)
          {:value, decimal(amount), currency}

        true ->
          nil
      end
    end
  end

  defp current_price({:value, amount, _currency}, _value, _quantity), do: amount

  defp current_price({:percent, percent}, _value, _quantity) do
    percent_to_price(percent)
  end

  defp current_price(_price, {:ok, value, _currency}, quantity) do
    if positive?(quantity) do
      divide_amounts(value, quantity)
    end
  end

  defp current_price(_price, _value, _quantity), do: nil

  defp holding_value(tags) do
    case Enum.find_value(tags, fn
           {"19A", value} -> if String.contains?(value, "HOLD"), do: value
           _other -> nil
         end) do
      nil ->
        nil

      value ->
        case Regex.run(~r/HOLD\/\/([A-Z]{3})?([+\-]?[\d.,]+)/, value) do
          [_, currency, amount] -> {:ok, decimal(amount), currency}
          _other -> nil
        end
    end
  end

  defp currency(tags, price, value, details) do
    cond do
      match?({:value, _, _}, price) ->
        {:value, _amount, currency} = price
        currency || "EUR"

      match?({:ok, _amount, _currency}, value) ->
        {:ok, _amount, currency} = value
        currency || "EUR"

      is_binary(details.currency) ->
        details.currency

      true ->
        currency_from_details(tags) || "EUR"
    end
  end

  defp currency_from_details(tags) do
    case tag(tags, "70E") do
      nil -> nil
      value -> regex_value(~r/\b([A-Z]{3})\b/, value)
    end
  end

  defp details(tags) do
    value = tag(tags, "70E") || ""

    %{
      type: holding_type(value),
      currency: regex_value(~r/\/1\/\/([A-Z]{3})/, value),
      purchase_price: purchase_price(value)
    }
  end

  defp holding_type(value) do
    cond do
      value =~ ~r/ETF/i -> "ETF"
      value =~ ~r/AKTIE|AKTIEN|SHARE|STOCK/i -> "Aktie"
      value =~ ~r/FONDS|FUND/i -> "Fonds"
      value =~ ~r/ANLEIHE|RENTE|BOND|OBLIGATION/i -> "Anleihe"
      true -> "Sonstiges"
    end
  end

  defp purchase_price(value) do
    case Regex.run(~r/\/\/2\/\/([+\-]?[\d.,]+)/, value) do
      [_, amount] -> decimal(amount)
      _other -> nil
    end
  end

  defp price_timestamp(tags) do
    value = tag(tags, "98A") || tag(tags, "98C")

    with true <- is_binary(value),
         [_, date | rest] <- Regex.run(~r/PRIC\/\/(\d{8})(\d{6})?/, value) do
      parse_datetime(date, List.first(rest) || "000000")
    else
      _other -> nil
    end
  end

  defp parse_datetime(
         <<year::binary-size(4), month::binary-size(2), day::binary-size(2)>>,
         <<hour::binary-size(2), minute::binary-size(2), second::binary-size(2)>>
       ) do
    with {:ok, date} <-
           Date.new(String.to_integer(year), String.to_integer(month), String.to_integer(day)),
         {:ok, time} <-
           Time.new(String.to_integer(hour), String.to_integer(minute), String.to_integer(second)),
         {:ok, datetime} <- DateTime.new(date, time) do
      datetime
    else
      _other -> nil
    end
  end

  defp parse_datetime(_date, _time), do: nil

  defp regex_value(regex, value) do
    case Regex.run(regex, value) do
      [_, match | _rest] -> match
      _other -> nil
    end
  end

  defp normalize_capture([whole | captures]) do
    [whole | Enum.map(captures, &normalize_capture_value/1)]
  end

  defp normalize_capture_value("UNIT"), do: :unit
  defp normalize_capture_value("FAMT"), do: :nominal
  defp normalize_capture_value(value), do: value

  defp decimal(value) do
    value
    |> to_string()
    |> String.replace(~r/[^\d,.\-+]/, "")
    |> normalize_number()
    |> case do
      "" -> "0"
      number -> number
    end
  end

  defp normalize_number(value) do
    value = String.replace_leading(value, "+", "")

    if String.contains?(value, ",") do
      value |> String.replace(".", "") |> String.replace(",", ".")
    else
      value
    end
  end

  defp positive?(value) do
    case Float.parse(value) do
      {number, _rest} -> number > 0
      :error -> false
    end
  end

  defp percent_to_price(percent) do
    case Float.parse(percent) do
      {number, _rest} -> format_float(number / 100)
      :error -> nil
    end
  end

  defp divide_amounts(value, quantity) do
    with {amount, _rest} <- Float.parse(value),
         {divisor, _rest} <- Float.parse(quantity),
         true <- divisor != 0 do
      format_float(amount / divisor)
    else
      _other -> nil
    end
  end

  defp format_float(number) do
    :erlang.float_to_binary(number, decimals: 4)
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
