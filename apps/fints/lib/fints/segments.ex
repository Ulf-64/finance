defmodule FinTS.Segments do
  # Internal module, not part of the public API; it may change in any
  # release.
  #
  # Declarative definitions for the FinTS segments the client needs.
  #
  # A definition is an ordered list of fields. A field is `{name, type,
  # options}`; a data element group is `{name, {:group, fields}, options}`. The
  # wire format flattens groups, so this module only has to regroup the flat
  # elements returned by `FinTS.Wire`.
  #
  # The definitions here cover the message envelope and the dialog setup. The
  # parameter segments (`HITANS`, `HIVPPS`, `HICAZS`, …) and the business
  # segments (`HKSAL`, `HKCAZ`, `HKCCS`, `HKIPZ`, …) follow in the later
  # milestones.
  #
  # Typed values:
  #
  #   * text types (`:an`, `:id`, `:code`, `:dig`, `:ctr`) are strings
  #   * `:num` and `:znum` are integers; `:znum` is zero-padded to `:length`
  #   * `:dat` is a `Date`, `:tim` is a `Time`
  #   * `:jn` is a boolean and renders as `J`/`N`
  #   * `:bin` is raw binary data and renders as `@<byte count>@<bytes>`
  #
  # Groups are maps with atom keys. Optional fields default to `nil`.
  @moduledoc false

  alias FinTS.Wire

  @type value :: String.t() | integer() | boolean() | Date.t() | Time.t() | binary() | nil
  @type type :: :an | :id | :code | :dig | :ctr | :num | :znum | :dat | :tim | :jn | :bin
  @type field ::
          {atom(), type(), keyword()}
          | {atom(), {:group, [field()]}, keyword()}
  @type segment :: %{
          required(:type) => String.t(),
          required(:version) => pos_integer(),
          required(:number) => pos_integer(),
          optional(:reference) => pos_integer() | nil,
          required(:fields) => %{atom() => value()}
        }

  @doc "Returns the fields of segment `type` version `version`, or `:error`."
  @spec definition(String.t(), integer()) :: {:ok, [field()]} | :error
  def definition("HNHBK", 3) do
    {:ok,
     [
       {:message_size, :znum, length: 12},
       {:hbci_version, :num, []},
       {:dialog_id, :id, []},
       {:message_number, :num, []},
       {:reference_message,
        {:group,
         [
           {:dialog_id, :id, []},
           {:message_number, :num, []}
         ]}, optional: true}
     ]}
  end

  def definition("HNHBS", 1) do
    {:ok, [{:message_number, :num, []}]}
  end

  def definition("HNVSK", 3) do
    {:ok,
     [
       {:security_profile,
        {:group,
         [
           {:security_method, :code, []},
           {:security_method_version, :num, []}
         ]}, []},
       {:security_function, :code, []},
       {:security_role, :code, []},
       {:security_identification_details,
        {:group,
         [
           {:identified_role, :code, []},
           {:cid, :bin, optional: true},
           {:identifier, :id, []}
         ]}, []},
       {:security_datetime,
        {:group,
         [
           {:date_time_type, :code, []},
           {:date, :dat, optional: true},
           {:time, :tim, optional: true}
         ]}, []},
       {:encryption_algorithm,
        {:group,
         [
           {:usage_encryption, :code, []},
           {:operation_mode, :code, []},
           {:encryption_algorithm, :code, []},
           {:algorithm_parameter_value, :bin, []},
           {:algorithm_parameter_name, :code, []},
           {:algorithm_parameter_iv_name, :code, []},
           {:algorithm_parameter_iv_value, :bin, optional: true}
         ]}, []},
       {:key_name,
        {:group,
         [
           {:bank_identifier,
            {:group,
             [
               {:country_identifier, :ctr, []},
               {:bank_code, :an, []}
             ]}, []},
           {:user_id, :id, []},
           {:key_type, :code, []},
           {:key_number, :num, []},
           {:key_version, :num, []}
         ]}, []},
       {:compression_function, :code, []},
       {:certificate,
        {:group,
         [
           {:certificate_type, :code, []},
           {:certificate_content, :bin, []}
         ]}, optional: true}
     ]}
  end

  def definition("HNVSD", 1) do
    {:ok, [{:data, :bin, []}]}
  end

  def definition("HNSHK", 4) do
    {:ok,
     [
       {:security_profile,
        {:group,
         [
           {:security_method, :code, []},
           {:security_method_version, :num, []}
         ]}, []},
       {:security_function, :code, []},
       {:security_reference, :an, []},
       {:security_application_area, :code, []},
       {:security_role, :code, []},
       {:security_identification_details,
        {:group,
         [
           {:identified_role, :code, []},
           {:cid, :bin, optional: true},
           {:identifier, :id, []}
         ]}, []},
       {:security_reference_number, :num, []},
       {:security_datetime,
        {:group,
         [
           {:date_time_type, :code, []},
           {:date, :dat, optional: true},
           {:time, :tim, optional: true}
         ]}, []},
       {:hash_algorithm,
        {:group,
         [
           {:usage_hash, :code, []},
           {:hash_algorithm, :code, []},
           {:algorithm_parameter_name, :code, []},
           {:algorithm_parameter_value, :bin, optional: true}
         ]}, []},
       {:signature_algorithm,
        {:group,
         [
           {:usage_signature, :code, []},
           {:signature_algorithm, :code, []},
           {:operation_mode, :code, []}
         ]}, []},
       {:key_name,
        {:group,
         [
           {:bank_identifier,
            {:group,
             [
               {:country_identifier, :ctr, []},
               {:bank_code, :an, []}
             ]}, []},
           {:user_id, :id, []},
           {:key_type, :code, []},
           {:key_number, :num, []},
           {:key_version, :num, []}
         ]}, []},
       {:certificate,
        {:group,
         [
           {:certificate_type, :code, []},
           {:certificate_content, :bin, []}
         ]}, optional: true}
     ]}
  end

  def definition("HNSHA", 2) do
    {:ok,
     [
       {:security_reference, :an, []},
       {:validation_result, :bin, optional: true},
       {:user_defined_signature,
        {:group,
         [
           {:pin, :an, []},
           {:tan, :an, optional: true}
         ]}, optional: true}
     ]}
  end

  def definition("HKIDN", 2) do
    {:ok,
     [
       {:bank_identifier,
        {:group,
         [
           {:country_identifier, :ctr, []},
           {:bank_code, :an, []}
         ]}, []},
       {:customer_id, :id, []},
       {:system_id, :id, []},
       {:system_id_status, :code, []}
     ]}
  end

  def definition("HKVVB", 3) do
    {:ok,
     [
       {:bpd_version, :num, []},
       {:upd_version, :num, []},
       {:language, :code, []},
       {:product_name, :an, []},
       {:product_version, :an, []}
     ]}
  end

  def definition("HKSYN", 3) do
    {:ok, [{:synchronization_mode, :code, []}]}
  end

  def definition("HISYN", 4) do
    {:ok,
     [
       {:system_id, :id, []},
       {:message_number, :num, optional: true},
       {:security_reference_signature_key, :num, optional: true},
       {:security_reference_digital_signature, :num, optional: true}
     ]}
  end

  def definition("HKEND", 1) do
    {:ok, [{:dialog_id, :id, []}]}
  end

  # v7 has the same request fields as v6; it is required for methods the bank
  # only lists in `HITANS v7` (DKB App).
  def definition("HKTAN", version) when version in [6, 7] do
    {:ok,
     [
       {:tan_process, :code, []},
       {:segment_type, :an, optional: true},
       {:account, {:group, kti1_fields()}, optional: true},
       {:task_hash_value, :bin, optional: true},
       {:task_reference, :an, optional: true},
       {:further_tan_follows, :jn, optional: true}
     ]}
  end

  # v6 has the same request fields as v5 (DKB offers only v6 to v8).
  def definition("HKSAL", version) when version in [5, 6] do
    {:ok,
     [
       {:account, {:group, account2_fields()}, []},
       {:all_accounts, :jn, []},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKKAU", 1) do
    {:ok,
     [
       {:account, {:group, account3_fields()}, []},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKKAU", 2) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKEKA", 3) do
    {:ok,
     [
       {:account, {:group, account3_fields()}, []},
       {:statement_format, :code, optional: true},
       {:statement_number, :num, []},
       {:statement_year, :num, length: 4},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKEKA", version) when version in [4, 5] do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:statement_format, :code, optional: true},
       {:statement_number, :num, []},
       {:statement_year, :num, length: 4},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  # Without statement number and year the bank sends the statements that were
  # not retrieved yet.
  def definition("HKEKP", version) when version in [1, 2] do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:statement_number, :num, optional: true},
       {:statement_year, :num, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKWPD", 4) do
    {:ok,
     [
       {:account, {:group, account2_fields()}, []},
       {:currency, :an, optional: true},
       {:quality, :num, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKWPD", 5) do
    {:ok,
     [
       {:account, {:group, account2_fields()}, []},
       {:currency, :an, optional: true},
       {:quality, :num, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKWPD", 6) do
    {:ok,
     [
       {:account, {:group, account3_fields()}, []},
       {:currency, :an, optional: true},
       {:quality, :num, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HIWPD", version) when version in [4, 5, 6] do
    {:ok, [{:holdings, :bin, []}]}
  end

  def definition("HIKAU", version) when version in [1, 2] do
    {:ok,
     [
       {:statement_number, :num, []},
       {:confirmation, :code, []},
       {:collection_possible, :jn, []},
       {:year, :num, optional: true},
       {:date_created, :dat, optional: true},
       {:time_created, :tim, optional: true},
       {:creation_type, :an, optional: true}
     ]}
  end

  def definition("HIEKA", version) when version in [3, 4] do
    {:ok,
     [
       {:statement_format, :code, optional: true},
       {:statement_period, {:group, report_period_fields()}, []},
       {:data, :bin, []},
       {:statement_info, :an, optional: true},
       {:customer_info, :an, optional: true},
       {:advertising_text, :an, optional: true},
       {:account_iban, :an, optional: true},
       {:account_bic, :an, optional: true},
       {:statement_name_1, :an, optional: true},
       {:statement_name_2, :an, optional: true},
       {:statement_name_extra, :an, optional: true},
       {:confirmation_code, :bin, optional: true}
     ]}
  end

  def definition("HIEKA", 5) do
    {:ok,
     [
       {:statement_format, :code, optional: true},
       {:statement_period, {:group, report_period_fields()}, []},
       {:date_created, :dat, optional: true},
       {:statement_year, :num, optional: true},
       {:statement_number, :num, optional: true},
       {:data, :bin, []},
       {:statement_info, :an, optional: true},
       {:customer_info, :an, optional: true},
       {:advertising_text, :an, optional: true},
       {:account_iban, :an, optional: true},
       {:account_bic, :an, optional: true},
       {:statement_name_1, :an, optional: true},
       {:statement_name_2, :an, optional: true},
       {:statement_name_extra, :an, optional: true},
       {:confirmation_code, :bin, optional: true}
     ]}
  end

  def definition("HIEKP", 1) do
    {:ok,
     [
       {:data, :bin, []},
       {:confirmation_code, :bin, optional: true}
     ]}
  end

  def definition("HIEKP", 2) do
    {:ok,
     [
       {:data, :bin, []},
       {:statement_period, {:group, report_period_fields()}, optional: true},
       {:date_created, :dat, optional: true},
       {:statement_year, :num, optional: true},
       {:statement_number, :num, optional: true},
       {:account_iban, :an, optional: true},
       {:account_bic, :an, optional: true},
       {:statement_name_1, :an, optional: true},
       {:statement_name_2, :an, optional: true},
       {:statement_name_extra, :an, optional: true},
       {:filename, :an, optional: true},
       {:confirmation_code, :bin, optional: true}
     ]}
  end

  def definition("HKCAZ", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:supported_camt_messages, {:group, [{:expected_type, :an, []}]}, []},
       {:all_accounts, :jn, []},
       {:date_start, :dat, optional: true},
       {:date_end, :dat, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKKAZ", version) when version in [5, 6] do
    {:ok,
     [
       {:account, {:group, account2_fields()}, []},
       {:all_accounts, :jn, []},
       {:date_start, :dat, optional: true},
       {:date_end, :dat, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKKAZ", 7) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:all_accounts, :jn, []},
       {:date_start, :dat, optional: true},
       {:date_end, :dat, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HIKAZ", version) when version in [5, 6, 7] do
    {:ok,
     [
       {:statement_booked, :bin, []},
       {:statement_pending, :bin, optional: true}
     ]}
  end

  def definition("HKVPP", 1) do
    {:ok,
     [
       {:supported_reports, {:group, [{:psrd, :an, []}]}, []},
       {:polling_id, :bin, optional: true},
       {:max_queries, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKVPA", 1) do
    {:ok, [{:vop_id, :bin, optional: true}]}
  end

  def definition("HKCCS", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:sepa_descriptor, :an, []},
       {:sepa_pain_message, :bin, []}
     ]}
  end

  def definition("HKCSE", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:sepa_descriptor, :an, []},
       {:sepa_pain_message, :bin, []}
     ]}
  end

  def definition("HKCSA", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:sepa_descriptor, :an, []},
       {:sepa_pain_message, :bin, []},
       {:order_id, :an, []}
     ]}
  end

  def definition("HKIPZ", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:sepa_descriptor, :an, []},
       {:sepa_pain_message, :bin, []}
     ]}
  end

  def definition("HKCDB", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:supported_sepa_messages, {:group, [{:sepa_descriptor, :an, []}]}, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKCSB", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:supported_sepa_messages, {:group, [{:sepa_descriptor, :an, []}]}, []},
       {:from_date, :dat, optional: true},
       {:to_date, :dat, optional: true},
       {:max_number_responses, :num, optional: true},
       {:touchdown_point, :an, optional: true}
     ]}
  end

  def definition("HKCSL", 1) do
    {:ok,
     [
       {:account, {:group, kti1_fields()}, []},
       {:sepa_descriptor, :an, optional: true},
       {:sepa_pain_message, :bin, optional: true},
       {:order_id, :an, []}
     ]}
  end

  def definition(_type, _version), do: :error

  defp kti1_fields do
    [
      {:iban, :an, optional: true},
      {:bic, :an, optional: true},
      {:account_number, :id, optional: true},
      {:subaccount_number, :id, optional: true},
      {:bank_identifier,
       {:group,
        [
          {:country_identifier, :ctr, optional: true},
          {:bank_code, :an, optional: true}
        ]}, optional: true}
    ]
  end

  defp account2_fields do
    [
      {:account_number, :id, optional: true},
      {:subaccount_number, :id, optional: true},
      {:country_identifier, :ctr, optional: true},
      {:bank_code, :an, optional: true}
    ]
  end

  defp account3_fields do
    [
      {:account_number, :id, []},
      {:subaccount_number, :id, optional: true},
      {:bank_identifier,
       {:group,
        [
          {:country_identifier, :ctr, []},
          {:bank_code, :an, []}
        ]}, []}
    ]
  end

  defp report_period_fields do
    [
      {:start_date, :dat, []},
      {:end_date, :dat, optional: true}
    ]
  end

  @doc """
  Decodes only the segment header and returns the raw elements.

  Parameter segments contain repeated and nested groups whose boundaries are
  ambiguous without a full definition. `FinTS.Params` uses this function to
  read them; the declarative business definitions follow in later milestones.
  """
  @spec decode_raw(Wire.segment()) ::
          {:ok,
           %{
             type: String.t(),
             number: integer(),
             version: integer(),
             reference: integer() | nil,
             elements: [Wire.element()]
           }}
          | {:error, term()}
  def decode_raw([header | elements]) when is_list(header) do
    with {:ok, type, number, version, reference} <- parse_header(header) do
      {:ok,
       %{
         type: type,
         number: number,
         version: version,
         reference: reference,
         elements: elements
       }}
    end
  end

  def decode_raw(segment), do: {:error, {:invalid_segment, segment}}

  @doc """
  Encodes a segment map into the generic representation of `FinTS.Wire`.

  The segment header comes from `:type`, `:number`, `:version` and the
  optional `:reference`. Missing required fields and unknown segment types
  return an error.
  """
  @spec encode(segment()) :: {:ok, Wire.segment()} | {:error, term()}
  def encode(%{type: type, version: version, number: number} = segment)
      when is_binary(type) and is_integer(version) and is_integer(number) do
    with {:ok, fields} <- definition(type, version),
         {:ok, elements} <- render_segment_fields(fields, Map.get(segment, :fields, %{})) do
      {:ok, [header(segment) | elements]}
    end
  end

  def encode(segment), do: {:error, {:invalid_segment, segment}}

  @doc """
  Decodes a generic segment from `FinTS.Wire` using its definition.

  Unknown segment types or versions return `{:error, {:unknown_segment, type,
  version}}`.
  """
  @spec decode(Wire.segment()) :: {:ok, segment()} | {:error, term()}
  def decode([header | elements]) when is_list(header) do
    with {:ok, type, number, version, reference} <- parse_header(header) do
      case definition(type, version) do
        {:ok, fields} ->
          with {:ok, values} <- decode_segment_fields(fields, elements) do
            {:ok,
             %{
               type: type,
               number: number,
               version: version,
               reference: reference,
               fields: values
             }}
          end

        :error ->
          {:error, {:unknown_segment, type, version}}
      end
    end
  end

  def decode(segment), do: {:error, {:invalid_segment, segment}}

  ## Encoding

  defp header(%{type: type, number: number, version: version} = segment) do
    header = [type, Integer.to_string(number), Integer.to_string(version)]

    case Map.get(segment, :reference) do
      nil -> header
      reference when is_integer(reference) -> header ++ [Integer.to_string(reference)]
    end
  end

  defp render_segment_fields(fields, values) do
    render_fields(fields, values)
  end

  defp render_group_fields(fields, values) do
    with {:ok, rendered} <- render_fields(fields, values) do
      case flatten(rendered) do
        [] -> {:ok, nil}
        [single] -> {:ok, single}
        scalars -> {:ok, scalars}
      end
    end
  end

  defp render_fields(fields, values) do
    fields
    |> Enum.reduce_while({:ok, []}, fn field, {:ok, acc} ->
      case render_field(field, values) do
        {:ok, rendered} -> {:cont, {:ok, [rendered | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rendered} -> {:ok, rendered |> Enum.reverse() |> trim_trailing()}
      error -> error
    end
  end

  defp render_field({name, {:group, fields}, opts}, values) do
    case Map.get(values, name) do
      nil ->
        if optional?(opts) do
          {:ok, nil}
        else
          render_group_fields(fields, %{})
        end

      group when is_map(group) ->
        render_group_fields(fields, group)

      other ->
        {:error, {:invalid_group, name, other}}
    end
  end

  defp render_field({name, type, opts}, values) do
    case Map.get(values, name) do
      nil ->
        if optional?(opts), do: {:ok, nil}, else: {:error, {:missing_field, name}}

      value ->
        render_value(type, value, opts)
    end
  end

  defp render_value(:jn, true, _opts), do: {:ok, "J"}
  defp render_value(:jn, false, _opts), do: {:ok, "N"}

  defp render_value(:dat, %Date{} = date, _opts) do
    {:ok, Calendar.strftime(date, "%Y%m%d")}
  end

  defp render_value(:tim, %Time{} = time, _opts) do
    {:ok, Calendar.strftime(time, "%H%M%S")}
  end

  defp render_value(:num, value, _opts) when is_integer(value) do
    {:ok, Integer.to_string(value)}
  end

  defp render_value(:znum, value, opts) when is_integer(value) do
    rendered = Integer.to_string(value)

    case Keyword.get(opts, :length) do
      nil -> {:ok, rendered}
      length -> {:ok, String.pad_leading(rendered, length, "0")}
    end
  end

  defp render_value(:bin, value, _opts) when is_binary(value), do: {:ok, {:binary, value}}

  defp render_value(type, values, _opts) when is_list(values) do
    values
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case render_value(type, value, []) do
        {:ok, rendered} -> {:cont, {:ok, [rendered | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rendered} -> {:ok, Enum.reverse(rendered)}
      error -> error
    end
  end

  defp render_value(_type, value, _opts) when is_binary(value), do: {:ok, value}
  defp render_value(type, value, _opts), do: {:error, {:invalid_value, type, value}}

  defp trim_trailing(rendered) do
    rendered
    |> Enum.reverse()
    |> Enum.drop_while(&is_nil/1)
    |> Enum.reverse()
    |> Enum.map(fn
      nil -> ""
      value -> value
    end)
  end

  defp flatten(elements) do
    Enum.flat_map(elements, fn
      element when is_list(element) -> flatten(element)
      element -> [element]
    end)
  end

  ## Decoding

  defp parse_header([type, number, version | rest]) when is_binary(type) do
    with {:ok, number} <- to_integer(number),
         {:ok, version} <- to_integer(version),
         {:ok, reference} <- parse_reference(rest) do
      {:ok, type, number, version, reference}
    end
  end

  defp parse_header(_header), do: {:error, :invalid_header}

  defp parse_reference([]), do: {:ok, nil}
  defp parse_reference([reference]), do: to_integer(reference)
  defp parse_reference(_rest), do: {:error, :invalid_header}

  defp decode_segment_fields(fields, elements) do
    do_decode_segment_fields(fields, elements, %{})
  end

  defp do_decode_segment_fields([], [], acc), do: {:ok, acc}

  defp do_decode_segment_fields([], _elements, _acc) do
    {:error, :trailing_elements}
  end

  defp do_decode_segment_fields([{name, spec, opts} | rest], elements, acc) do
    case elements do
      [] ->
        if optional?(opts) do
          do_decode_segment_fields(rest, [], Map.put(acc, name, nil))
        else
          {:error, {:missing_field, name}}
        end

      [element | remaining] ->
        with {:ok, value} <- decode_element(spec, element) do
          do_decode_segment_fields(rest, remaining, Map.put(acc, name, value))
        end
    end
  end

  defp decode_element({:group, fields}, element) do
    scalars = if is_list(element), do: element, else: [element]
    decode_group_fields(fields, scalars)
  end

  defp decode_element(type, element), do: parse_value(type, element)

  defp decode_group_fields(fields, scalars) do
    do_decode_group_fields(fields, scalars, %{})
  end

  defp do_decode_group_fields([], [], acc), do: {:ok, acc}

  defp do_decode_group_fields([], extra, _acc) do
    {:error, {:trailing_group_elements, extra}}
  end

  defp do_decode_group_fields([{name, spec, opts} = field | rest], scalars, acc) do
    {min, max} = field_width(field)
    rest_min = fields_min_width(rest)
    available = length(scalars)

    if available < min do
      {:error, {:missing_field, name}}
    else
      take = min + max(0, min(max - min, available - min - rest_min))
      {taken, remaining} = Enum.split(scalars, take)

      with {:ok, value} <- decode_taken(spec, taken, opts) do
        do_decode_group_fields(rest, remaining, Map.put(acc, name, value))
      end
    end
  end

  defp decode_taken({:group, fields}, [], opts) do
    if optional?(opts) do
      {:ok, nil}
    else
      decode_group_fields(fields, [])
    end
  end

  defp decode_taken({:group, fields}, scalars, _opts) do
    decode_group_fields(fields, scalars)
  end

  defp decode_taken(_type, [], _opts), do: {:ok, nil}
  defp decode_taken(type, [value], _opts), do: parse_value(type, value)

  defp decode_taken(_type, values, _opts) do
    {:error, {:unexpected_values, values}}
  end

  defp field_width({_name, {:group, fields}, opts}) do
    min = fields_min_width(fields)
    max = fields_max_width(fields)
    if optional?(opts), do: {0, max}, else: {min, max}
  end

  defp field_width({_name, _type, opts}) do
    if optional?(opts), do: {0, 1}, else: {1, 1}
  end

  defp fields_min_width(fields) do
    Enum.reduce(fields, 0, fn field, acc -> acc + elem(field_width(field), 0) end)
  end

  defp fields_max_width(fields) do
    Enum.reduce(fields, 0, fn field, acc -> acc + elem(field_width(field), 1) end)
  end

  defp parse_value(_type, ""), do: {:ok, nil}
  defp parse_value(:bin, {:binary, data}), do: {:ok, data}
  defp parse_value(:bin, text) when is_binary(text), do: {:ok, text}
  defp parse_value(:jn, "J"), do: {:ok, true}
  defp parse_value(:jn, "N"), do: {:ok, false}
  defp parse_value(:num, text) when is_binary(text), do: to_integer(text)
  defp parse_value(:znum, text) when is_binary(text), do: to_integer(text)
  defp parse_value(:dat, text) when is_binary(text), do: parse_date(text)
  defp parse_value(:tim, text) when is_binary(text), do: parse_time(text)
  defp parse_value(_type, text) when is_binary(text), do: {:ok, text}
  defp parse_value(_type, value), do: {:error, {:unexpected_value, value}}

  defp to_integer(text) when is_binary(text) do
    case Integer.parse(text) do
      {value, ""} -> {:ok, value}
      _other -> {:error, {:invalid_integer, text}}
    end
  end

  defp to_integer(value), do: {:error, {:invalid_integer, value}}

  defp parse_date(text) when byte_size(text) == 8 do
    with {:ok, year} <- to_integer(binary_part(text, 0, 4)),
         {:ok, month} <- to_integer(binary_part(text, 4, 2)),
         {:ok, day} <- to_integer(binary_part(text, 6, 2)),
         {:ok, date} <- Date.new(year, month, day) do
      {:ok, date}
    else
      _other -> {:error, {:invalid_date, text}}
    end
  end

  defp parse_date(text), do: {:error, {:invalid_date, text}}

  defp parse_time(text) when byte_size(text) == 6 do
    with {:ok, hour} <- to_integer(binary_part(text, 0, 2)),
         {:ok, minute} <- to_integer(binary_part(text, 2, 2)),
         {:ok, second} <- to_integer(binary_part(text, 4, 2)),
         {:ok, time} <- Time.new(hour, minute, second) do
      {:ok, time}
    else
      _other -> {:error, {:invalid_time, text}}
    end
  end

  defp parse_time(text), do: {:error, {:invalid_time, text}}

  defp optional?(opts), do: Keyword.get(opts, :optional, false)
end
