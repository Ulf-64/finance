defmodule FinTS.Params do
  @moduledoc """
  Reads the bank and user parameters (BPD/UPD) from a FinTS dialog.

  The parameter segments contain repeated and nested groups whose boundaries
  are not always clear from the wire format alone. `FinTS.Segments.decode_raw/1`
  provides the raw elements; this module maps the parts the client needs:

    * bank identification, BPD version, maximum message length
    * TAN methods from `HITANS v6` (comdirect: 901 mobileTAN, 902 photoTAN)
      and `HITANS v7` (DKB: 940 DKB App, decoupled); the highest version wins
    * VoP parameters from `HIVPPS v1`
    * camt, SEPA and instant-payment formats
    * PIN/TAN lengths and the enabled jobs from `HIPINS v1`
    * accounts from `HIUPA v4`/`HIUPD v6`

  The parser ignores segments and versions it does not know, so a newer BPD
  does not break the dialog.
  """

  alias FinTS.{Segments, Wire}

  @type account :: %{
          account_number: String.t() | nil,
          subaccount: String.t() | nil,
          bank_country: String.t() | nil,
          bank_code: String.t() | nil,
          iban: String.t() | nil,
          customer_id: String.t() | nil,
          account_type: String.t() | nil,
          currency: String.t() | nil,
          owner_1: String.t() | nil,
          owner_2: String.t() | nil,
          product: String.t() | nil,
          limit: map() | nil,
          allowed_transactions: [map()]
        }

  defstruct bpd_version: nil,
            bank_identifier: nil,
            bank_name: nil,
            number_tasks: nil,
            supported_languages: [],
            supported_hbci_versions: [],
            max_message_length: nil,
            communication_address: nil,
            tan_methods: [],
            tan_version: 0,
            vop: nil,
            camt_formats: [],
            sepa_formats: [],
            instant_formats: [],
            instant_purpose_codes: [],
            statement_max_days: %{},
            pin_tan: nil,
            jobs: %{},
            parameter_versions: %{},
            upd_version: nil,
            upd_usage: nil,
            user_identifier: nil,
            accounts: []

  @type t :: %__MODULE__{}

  @doc "Parses all BPD/UPD segments of a message (also inside `HNVSD`)."
  @spec parse([FinTS.segment()]) :: t()
  def parse(segments) when is_list(segments), do: parse_segments(segments, %__MODULE__{})

  @doc "Parses more segments into an existing parameter set (for example BPD then UPD)."
  @spec parse([FinTS.segment()], t()) :: t()
  def parse(segments, %__MODULE__{} = params) when is_list(segments) do
    parse_segments(segments, params)
  end

  @doc "Decodes a message and parses its BPD/UPD segments."
  @spec from_message(binary()) :: {:ok, t()} | {:error, term()}
  def from_message(message) when is_binary(message) do
    with {:ok, segments} <- Wire.decode(message) do
      {:ok, parse(segments)}
    end
  end

  @doc "Returns the account with `iban`, or `nil`."
  @spec account(t(), String.t()) :: account() | nil
  def account(%__MODULE__{accounts: accounts}, iban) do
    Enum.find(accounts, &(&1.iban == iban))
  end

  @doc "Whether `HIPINS` enables the job, for example `\"HKCCS\"`."
  @spec supports?(t(), String.t()) :: boolean()
  def supports?(%__MODULE__{jobs: jobs}, job), do: Map.get(jobs, job, false)

  @doc """
  Returns the highest supported request version for `request_type`.

  The BPD names the parameter segment `HIKAUS` for `HKKAU`, `HIEKAS` for
  `HKEKA` and so on. Without a stored BPD (older `fints_states`) the first
  candidate is used; `:error` means the bank explicitly does not offer the
  job.
  """
  @spec command_version(t(), String.t(), [pos_integer()]) ::
          {:ok, pos_integer()} | :error
  def command_version(%__MODULE__{} = params, request_type, candidates) do
    parameter = parameter_segment(request_type)
    available = Map.get(params.parameter_versions, parameter, [])

    cond do
      available != [] ->
        case Enum.find(candidates, &(&1 in available)) do
          nil -> :error
          version -> {:ok, version}
        end

      map_size(params.jobs) > 0 and not Map.has_key?(params.jobs, request_type) ->
        :error

      true ->
        {:ok, hd(candidates)}
    end
  end

  @doc "Returns the TAN method with `code`, or `nil`."
  @spec tan_method(t(), String.t()) :: map() | nil
  def tan_method(%__MODULE__{tan_methods: methods}, code) do
    Enum.find(methods, fn method -> (method[:code] || method["code"]) == code end)
  end

  @doc "Returns the first camt format, or `nil`."
  def camt_format(%__MODULE__{camt_formats: formats}), do: List.first(formats)

  @doc "Returns the first SEPA format, or `nil`."
  def sepa_format(%__MODULE__{sepa_formats: formats}), do: List.first(formats)

  @doc "Returns the first instant-payment format, or `nil`."
  def instant_format(%__MODULE__{instant_formats: formats}), do: List.first(formats)

  @doc """
  Returns the maximum number of days the bank provides per request for
  `"HKCAZ"` (camt) or `"HKKAZ"` (MT940), or `nil` when the BPD has no value.
  """
  @spec statement_max_days(t(), String.t()) :: pos_integer() | nil
  def statement_max_days(%__MODULE__{statement_max_days: days}, job), do: Map.get(days, job)

  ## Parsing

  defp parse_segments(segments, acc), do: Enum.reduce(segments, acc, &parse_segment/2)

  defp parse_segment(segment, acc) do
    case Segments.decode_raw(segment) do
      {:ok, %{type: "HNVSD", elements: [data]}} ->
        with {:binary, inner} <- data,
             {:ok, segments} <- Wire.decode(inner) do
          parse_segments(segments, acc)
        else
          _other -> acc
        end

      {:ok, raw} ->
        apply_raw(raw, acc)

      {:error, _reason} ->
        acc
    end
  end

  defp apply_raw(%{type: "HIBPA", version: 3, elements: elements}, acc) do
    %{
      acc
      | bpd_version: integer(element(elements, 0)),
        bank_identifier: bank_identifier(element(elements, 1)),
        bank_name: text(element(elements, 2)),
        number_tasks: integer(element(elements, 3)),
        supported_languages: values(element(elements, 4)),
        supported_hbci_versions: values(element(elements, 5)),
        max_message_length: integer(element(elements, 6))
    }
  end

  defp apply_raw(%{type: "HIKOM", version: 4, elements: elements}, acc) do
    address =
      elements
      |> Enum.drop(2)
      |> Enum.find_value(&communication_address/1)

    %{acc | communication_address: address}
  end

  # A bank may send several `HITANS` versions; methods that only exist in v7
  # (DKB App) are missing from v6, so the highest version wins. Its version is
  # also the `HKTAN` version to send.
  defp apply_raw(%{type: "HITANS", version: version, elements: elements}, acc)
       when version in [6, 7] do
    case values(element(elements, 3)) do
      [_onestep, _multiple, _hash | methods] when version >= acc.tan_version ->
        %{acc | tan_methods: tan_methods(methods, version), tan_version: version}

      _other ->
        acc
    end
  end

  defp apply_raw(%{type: "HIVPPS", version: 1, elements: elements}, acc) do
    case values(element(elements, 3)) do
      [max, structured, complete, batch, multiple, reports | segments] ->
        %{
          acc
          | vop: %{
              max_transactions: integer(max),
              notice_structured: boolean(structured),
              report_complete: complete,
              batch_allowed: boolean(batch),
              multiple_allowed: boolean(multiple),
              report_formats: reports,
              payment_order_segments: segments
            }
        }

      _other ->
        acc
    end
  end

  defp apply_raw(%{type: "HICAZS", version: 1, elements: elements}, acc) do
    case values(element(elements, 3)) do
      [max_days, _entries, _all | formats] ->
        acc
        |> put_parameter_version("HICAZS", 1)
        |> put_statement_max_days("HKCAZ", integer(max_days))
        |> Map.put(:camt_formats, formats)

      _other ->
        acc
    end
  end

  # `HIKAZS` carries the MT940 storage duration as the first value of the
  # parameter group (`+max_orders+signatures+<days>:J:N`).
  defp apply_raw(%{type: "HIKAZS", version: version, elements: elements}, acc) do
    max_days =
      elements
      |> element(2)
      |> values()
      |> List.first()
      |> integer()

    acc
    |> put_parameter_version("HIKAZS", version)
    |> put_statement_max_days("HKKAZ", max_days)
  end

  defp apply_raw(%{type: "HISPAS", version: 1, elements: elements}, acc) do
    case values(element(elements, 3)) do
      [_single, _national, _structured | formats] -> %{acc | sepa_formats: formats}
      _other -> acc
    end
  end

  defp apply_raw(%{type: "HIIPZS", version: 1, elements: elements}, acc) do
    case values(element(elements, 3)) do
      [purposes | formats] ->
        %{
          acc
          | instant_purpose_codes: split_list(purposes),
            instant_formats: formats
        }

      _other ->
        acc
    end
  end

  defp apply_raw(%{type: "HIPINS", version: 1, elements: elements}, acc) do
    case values(element(elements, 3)) do
      [min_pin, max_pin, max_tan, user_label, customer_label | rest] ->
        %{
          acc
          | pin_tan: %{
              min_pin_length: integer(min_pin),
              max_pin_length: integer(max_pin),
              max_tan_length: integer(max_tan),
              user_id_label: text(user_label),
              customer_id_label: text(customer_label)
            },
            jobs: jobs(rest)
        }

      _other ->
        acc
    end
  end

  defp apply_raw(%{type: "HIUPA", version: 4, elements: elements}, acc) do
    %{
      acc
      | user_identifier: text(element(elements, 0)),
        upd_version: integer(element(elements, 1)),
        upd_usage: text(element(elements, 2))
    }
  end

  defp apply_raw(%{type: "HIUPD", version: 6, elements: elements}, acc) do
    %{acc | accounts: acc.accounts ++ [account(elements)]}
  end

  defp apply_raw(%{type: type, version: version}, acc)
       when is_binary(type) and is_integer(version) do
    if parameter_segment?(type) do
      %{
        acc
        | parameter_versions: Map.update(acc.parameter_versions, type, [version], &[version | &1])
      }
    else
      acc
    end
  end

  defp apply_raw(_raw, acc), do: acc

  ## TAN methods

  defp tan_methods(scalars, 6), do: do_tan_methods(scalars, [])
  defp tan_methods(scalars, 7), do: do_tan_methods_v7(scalars, [])

  # v7 has 26 fields per method: the 20 of v6, the number of TAN media and
  # five decoupled polling fields. The bank may cut trailing empty fields of
  # the last method.
  defp do_tan_methods_v7(scalars, acc) when length(scalars) >= 20 do
    {method, rest} = Enum.split(scalars, 26)
    {base, _media_and_polling} = Enum.split(method, 20)
    do_tan_methods_v7(rest, [tan_method(base) | acc])
  end

  defp do_tan_methods_v7(_scalars, acc), do: Enum.reverse(acc)

  defp do_tan_methods(scalars, acc) when length(scalars) >= 20 do
    {method, rest} = Enum.split(scalars, 20)
    do_tan_methods(drop_optional_media(rest), [tan_method(method) | acc])
  end

  defp do_tan_methods(_scalars, acc), do: Enum.reverse(acc)

  defp tan_method(method) do
    [
      code,
      process,
      tech_id,
      zka_id,
      _zka_version,
      name,
      max_input,
      format,
      return_text,
      max_return,
      multiple,
      _time_assoc,
      cancel,
      _sms_charge,
      _principal,
      _challenge_class,
      challenge_structured,
      init_mode,
      _description,
      hhd_uc
    ] = method

    %{
      code: code,
      tan_process: process,
      tech_id: tech_id,
      name: name,
      # "Decoupled"/"DecoupledPush": approved in an app, no TAN to type.
      decoupled: is_binary(zka_id) and String.starts_with?(zka_id, "Decoupled"),
      max_length_input: integer(max_input),
      allowed_format: format,
      text_return_value: return_text,
      max_length_return_value: integer(max_return),
      multiple_tans_allowed: boolean(multiple),
      cancel_allowed: boolean(cancel),
      challenge_structured: boolean(challenge_structured),
      initialization_mode: init_mode,
      response_hhd_uc_required: boolean(hhd_uc)
    }
  end

  # `supported_media_number` is the optional last field of a method. The bank
  # sends it as an empty placeholder for one method and omits it for the last.
  defp drop_optional_media([value | rest]) when length(rest) >= 20 do
    if value in ["", nil] or digits?(value), do: rest, else: [value | rest]
  end

  defp drop_optional_media(rest), do: rest

  ## Accounts

  defp account(elements) do
    information = values(element(elements, 0))

    %{
      account_number: text_at(information, 0),
      subaccount: text_at(information, 1),
      bank_country: text_at(information, 2),
      bank_code: text_at(information, 3),
      iban: text(element(elements, 1)),
      customer_id: text(element(elements, 2)),
      account_type: text(element(elements, 3)),
      currency: text(element(elements, 4)),
      owner_1: text(element(elements, 5)),
      owner_2: text(element(elements, 6)),
      product: text(element(elements, 7)),
      limit: limit(element(elements, 8)),
      allowed_transactions:
        elements
        |> Enum.drop(9)
        |> Enum.map(&allowed_transaction/1)
        |> Enum.reject(&is_nil/1)
    }
  end

  defp limit(element) do
    case values(element) do
      [] ->
        nil

      [""] ->
        nil

      values ->
        %{
          type: text_at(values, 0),
          amount: text_at(values, 1),
          currency: text_at(values, 2),
          days: integer(text_at(values, 3))
        }
    end
  end

  defp allowed_transaction(element) do
    case values(element) do
      [transaction | rest] ->
        if transaction in ["", nil] do
          nil
        else
          %{
            transaction: transaction,
            required_signatures: integer(Enum.at(rest, 0)),
            limit_type: text_at(rest, 1),
            limit_amount: text_at(rest, 2),
            limit_currency: text_at(rest, 3),
            limit_days: integer(text_at(rest, 4))
          }
        end

      [] ->
        nil
    end
  end

  ## Helpers

  defp jobs(scalars) do
    scalars
    |> Enum.chunk_every(2)
    |> Enum.reduce(%{}, fn
      [job, flag], acc when is_binary(job) and job != "" -> Map.put(acc, job, boolean(flag))
      _other, acc -> acc
    end)
  end

  defp parameter_segment?(type) do
    String.starts_with?(type, "HI") and String.ends_with?(type, "S") and
      type not in ["HIRMG", "HIRMS"]
  end

  defp put_parameter_version(params, type, version) do
    %{
      params
      | parameter_versions:
          Map.update(params.parameter_versions, type, [version], &[version | &1])
    }
  end

  defp put_statement_max_days(params, _job, nil), do: params

  defp put_statement_max_days(params, job, days) when is_integer(days) and days > 0 do
    %{params | statement_max_days: Map.put(params.statement_max_days, job, days)}
  end

  defp put_statement_max_days(params, _job, _days), do: params

  defp parameter_segment("HKEKA"), do: "HIEKAS"

  defp parameter_segment(<<head::binary-size(1), _::binary-size(1), rest::binary>>),
    do: head <> "I" <> rest <> "S"

  defp communication_address(element) do
    case values(element) do
      [_service, address | _] when is_binary(address) and address != "" -> address
      [address | _] when is_binary(address) and address != "" -> address
      _other -> nil
    end
  end

  defp bank_identifier(element) do
    case values(element) do
      [country, bank_code | _] -> %{country: text(country), bank_code: text(bank_code)}
      _other -> nil
    end
  end

  defp element(elements, index), do: Enum.at(elements, index)

  defp values(element) when is_binary(element), do: [element]
  defp values(element) when is_list(element), do: element
  defp values(_element), do: []

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil

  defp text_at(values, index), do: values |> Enum.at(index) |> text()

  defp integer(value) do
    case text(value) do
      nil ->
        nil

      value ->
        case Integer.parse(value) do
          {number, ""} -> number
          _other -> nil
        end
    end
  end

  defp boolean("J"), do: true
  defp boolean("N"), do: false
  defp boolean(_value), do: nil

  defp digits?(value) when is_binary(value) and value != "" do
    String.match?(value, ~r/^\d+$/)
  end

  defp digits?(_value), do: false

  defp split_list(nil), do: []

  defp split_list(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end
end
