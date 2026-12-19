defmodule FinTS.Envelope do
  # Internal module, not part of the public API; it may change in any
  # release.
  #
  # Builds and reads the FinTS 3.0 message envelope for PIN/TAN.
  #
  # An outgoing message is wrapped as:
  #
  #     HNHBK  message header with the final byte length
  #     HNVSK  security header (PIN/TAN)
  #     HNVSD  signature header, body and signature footer as binary data
  #     HNHBS  message footer with the message number
  #
  # Without a PIN the message is anonymous and contains only the body in
  # `HNVSD`; with a PIN the inner message is `HNSHK`, body, `HNSHA` and the PIN
  # (and TAN) travel in `HNSHA`.
  #
  # Segment numbers are assigned here: `HNHBK` is 1, `HNSHK` is 2, the body
  # follows, `HNSHA` closes the inner message, then `HNVSK` takes 998, `HNVSD`
  # 999 and `HNHBS` the number after the inner segments. The body segments can
  # therefore be passed with any placeholder number.
  #
  # PIN/TAN relies on TLS; `HNVSK`/`HNVSD` do not encrypt the message content.
  # The encryption algorithm group is the value the PIN/TAN procedure prescribes
  # and contains eight zero bytes as the key parameter.
  @moduledoc false

  alias FinTS.Segments
  alias FinTS.Wire

  @type security :: %{
          required(:bank) => %{
            required(:country) => String.t(),
            required(:bank_code) => String.t()
          },
          required(:user_id) => String.t(),
          optional(:system_id) => String.t() | nil,
          optional(:pin) => String.t() | nil,
          optional(:tan) => String.t() | nil,
          optional(:security_reference) => String.t(),
          optional(:security_function) => String.t(),
          optional(:now) => NaiveDateTime.t()
        }

  defstruct dialog_id: "0",
            message_number: 1,
            reference: nil,
            security: nil,
            segments: []

  @type t :: %__MODULE__{
          dialog_id: String.t(),
          message_number: pos_integer(),
          reference: nil | {String.t(), integer()},
          security: security() | nil,
          segments: [Wire.segment()]
        }

  @doc "Builds an envelope with the given fields."
  @spec new(keyword()) :: t()
  def new(opts \\ []), do: struct(__MODULE__, opts)

  @doc "Appends one body segment in the generic representation of `FinTS.Wire`."
  @spec add(t(), Wire.segment()) :: t()
  def add(%__MODULE__{} = envelope, segment) when is_list(segment) do
    %{envelope | segments: envelope.segments ++ [segment]}
  end

  @doc """
  Encodes the envelope and computes the message size in `HNHBK`.

  Returns an error when a strict segment definition rejects the generated
  envelope, which can only happen for invalid security parameters.
  """
  @spec encode(t()) :: {:ok, binary()} | {:error, term()}
  def encode(%__MODULE__{} = envelope) do
    with {:ok, segments} <- build_segments(envelope, 0) do
      size = segments |> Wire.encode() |> byte_size()

      with {:ok, segments} <- build_segments(envelope, size) do
        {:ok, Wire.encode(segments)}
      end
    end
  end

  @doc """
  Reads an envelope and returns its dialog id, message number and body.

  The body is the inner message without `HNSHK` and `HNSHA`; for an
  unencrypted message it is the whole message without its header and footer.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, term()}
  def decode(binary) when is_binary(binary) do
    with {:ok, segments} <- Wire.decode(binary),
         {:ok, header} <- find_header(segments),
         {:ok, hnhbk} <- Segments.decode(header),
         {:ok, inner} <- inner_segments(segments) do
      fields = hnhbk.fields

      {:ok,
       %__MODULE__{
         dialog_id: fields.dialog_id,
         message_number: fields.message_number,
         reference: reference(fields.reference_message),
         segments:
           Enum.reject(inner, fn segment ->
             segment == [] or
               segment_type(segment) in ["HNHBK", "HNHBS", "HNVSK", "HNSHK", "HNSHA"]
           end)
       }}
    end
  end

  ## Building

  defp build_segments(%__MODULE__{security: nil} = envelope, size) do
    with {:ok, body} <- renumber_body(envelope.segments, 2) do
      hnhbs_number = length(body) + 2

      segments = [hnhbk(envelope, size) | body] ++ [hnhbs(envelope, hnhbs_number)]

      encode_all(segments)
    end
  end

  defp build_segments(%__MODULE__{} = envelope, size) do
    security = envelope.security

    with {:ok, inner} <- inner_segments(envelope, security) do
      inner_count = length(inner)
      hnhbs_number = inner_count + 2
      hnvds = hnvds(Wire.encode(inner))

      segments = [
        hnhbk(envelope, size),
        hnvsk(security),
        hnvds,
        hnhbs(envelope, hnhbs_number)
      ]

      encode_all(segments)
    end
  end

  defp inner_segments(envelope, security) do
    pin? = is_binary(security[:pin])
    inner_start = if pin?, do: 3, else: 2

    with {:ok, body} <- renumber_body(envelope.segments, inner_start) do
      if pin? do
        reference = security_reference(security)

        with {:ok, hnshk} <- Segments.encode(hnshk(security, 2, reference)),
             {:ok, hnsha} <-
               Segments.encode(hnsha(security, inner_start + length(body), reference)) do
          {:ok, [hnshk | body] ++ [hnsha]}
        end
      else
        {:ok, body}
      end
    end
  end

  defp renumber_body(segments, start) do
    segments
    |> Enum.with_index(start)
    |> Enum.reduce_while({:ok, []}, fn {segment, number}, {:ok, acc} ->
      case encode_segment(segment) do
        {:ok, raw} -> {:cont, {:ok, [renumber(raw, number) | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, encoded} -> {:ok, Enum.reverse(encoded)}
      error -> error
    end
  end

  defp encode_all(segments) do
    Enum.reduce_while(segments, {:ok, []}, fn segment, {:ok, acc} ->
      case encode_segment(segment) do
        {:ok, encoded} -> {:cont, {:ok, [encoded | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, encoded} -> {:ok, Enum.reverse(encoded)}
      error -> error
    end
  end

  defp encode_segment(segment) when is_map(segment), do: Segments.encode(segment)
  defp encode_segment(segment) when is_list(segment), do: {:ok, segment}

  defp renumber([header | fields], number) when is_list(header) do
    [List.replace_at(header, 1, Integer.to_string(number)) | fields]
  end

  defp hnhbk(envelope, size) do
    %{
      type: "HNHBK",
      number: 1,
      version: 3,
      fields: %{
        message_size: size,
        hbci_version: 300,
        dialog_id: envelope.dialog_id,
        message_number: envelope.message_number,
        reference_message: reference_message(envelope.reference)
      }
    }
  end

  defp hnvsk(security) do
    %{
      type: "HNVSK",
      number: 998,
      version: 3,
      fields: %{
        security_profile: %{
          security_method: "PIN",
          security_method_version: security[:security_method_version] || 1
        },
        security_function: "998",
        security_role: "1",
        security_identification_details: identification_details(security),
        security_datetime: security_datetime(security),
        encryption_algorithm: %{
          usage_encryption: "2",
          operation_mode: "2",
          encryption_algorithm: "13",
          algorithm_parameter_value: <<0::64>>,
          algorithm_parameter_name: "5",
          algorithm_parameter_iv_name: "1",
          algorithm_parameter_iv_value: nil
        },
        key_name: key_name(security, "V"),
        compression_function: "0",
        certificate: nil
      }
    }
  end

  defp hnvds(data) do
    %{type: "HNVSD", number: 999, version: 1, fields: %{data: data}}
  end

  defp hnshk(security, number, reference) do
    %{
      type: "HNSHK",
      number: number,
      version: 4,
      fields: %{
        security_profile: %{
          security_method: "PIN",
          security_method_version: security[:security_method_version] || 1
        },
        security_function: security[:security_function] || "999",
        security_reference: reference,
        security_application_area: "1",
        security_role: "1",
        security_identification_details: identification_details(security),
        security_reference_number: 1,
        security_datetime: security_datetime(security),
        hash_algorithm: %{
          usage_hash: "1",
          hash_algorithm: "999",
          algorithm_parameter_name: "1",
          algorithm_parameter_value: nil
        },
        signature_algorithm: %{
          usage_signature: "6",
          signature_algorithm: "10",
          operation_mode: "16"
        },
        key_name: key_name(security, "S"),
        certificate: nil
      }
    }
  end

  defp hnsha(security, number, reference) do
    %{
      type: "HNSHA",
      number: number,
      version: 2,
      fields: %{
        security_reference: reference,
        validation_result: nil,
        user_defined_signature: %{
          pin: security[:pin],
          tan: security[:tan]
        }
      }
    }
  end

  defp hnhbs(envelope, number) do
    %{
      type: "HNHBS",
      number: number,
      version: 1,
      fields: %{message_number: envelope.message_number}
    }
  end

  defp identification_details(security) do
    %{
      identified_role: "1",
      cid: nil,
      identifier: security[:system_id] || "0"
    }
  end

  defp key_name(security, key_type) do
    bank = security[:bank] || %{}

    %{
      bank_identifier: %{
        country_identifier: bank[:country] || "",
        bank_code: bank[:bank_code] || ""
      },
      user_id: security[:user_id] || "",
      key_type: key_type,
      key_number: 0,
      key_version: 0
    }
  end

  defp security_datetime(security) do
    now = security[:now] || NaiveDateTime.utc_now()

    %{
      date_time_type: "1",
      date: NaiveDateTime.to_date(now),
      time: now |> NaiveDateTime.to_time() |> Time.truncate(:second)
    }
  end

  defp security_reference(security) do
    security[:security_reference] || Integer.to_string(1_000_000 + :rand.uniform(9_000_000) - 1)
  end

  defp reference_message(nil), do: nil

  defp reference_message({dialog_id, message_number}) do
    %{dialog_id: dialog_id, message_number: message_number}
  end

  ## Reading

  defp find_header(segments) do
    case Enum.find(segments, &(segment_type(&1) == "HNHBK")) do
      nil -> {:error, :missing_header}
      header -> {:ok, header}
    end
  end

  defp inner_segments(segments) do
    case Enum.find(segments, &(segment_type(&1) == "HNVSD")) do
      nil ->
        {:ok, segments}

      hnvds ->
        with {:ok, decoded} <- Segments.decode(hnvds),
             data when is_binary(data) <- decoded.fields.data do
          Wire.decode(data)
        else
          {:error, _reason} = error -> error
          _other -> {:error, :invalid_encrypted_data}
        end
    end
  end

  defp segment_type([header | _fields]) when is_list(header) do
    case header do
      [type | _rest] when is_binary(type) -> type
      _other -> nil
    end
  end

  defp segment_type(_segment), do: nil

  defp reference(nil), do: nil
  defp reference(%{dialog_id: dialog_id, message_number: number}), do: {dialog_id, number}
end
