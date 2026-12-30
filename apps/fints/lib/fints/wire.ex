defmodule FinTS.Wire do
  # Internal module, not part of the public API; it may change in any
  # release.
  #
  # Encoder and decoder for the FinTS 3.0 wire format.
  #
  # A message is a list of segments, a segment is a list of data elements, and a
  # data element is either a text value, a binary value (`{:binary, data}`) or a
  # data element group. The wire format flattens groups, so a decoded group is a
  # flat list of scalars; `FinTS.Segments` knows how to regroup it.
  #
  # Escaping follows the specification: `?+`, `?:`, `?'`, `?@` and `??` encode
  # the separator characters. Binary data is written as `@<byte count>@<bytes>`
  # and is never escaped.
  #
  # Decoding preserves empty elements and trailing separators, therefore
  # `encode(decode(message)) == message` for every well-formed message.
  @moduledoc false

  defmodule DecodeError do
    @moduledoc "Raised by `decode!/1` for malformed messages."
    defexception [:message]
  end

  @type scalar :: binary() | {:binary, binary()}
  @type element :: scalar() | [scalar()]
  @type segment :: [element()]
  @type message :: [segment()]

  @doc """
  Decodes a FinTS message into segments, data elements and data element groups.

  Returns an error for a dangling or invalid escape, an unterminated segment
  and a truncated or malformed binary value.
  """
  @spec decode(binary()) :: {:ok, message()} | {:error, String.t()}
  def decode(message) when is_binary(message) do
    with {:ok, tokens} <- tokenize(message, [], []) do
      split_segments(tokens)
    end
  end

  @doc "Like `decode/1`, but raises `FinTS.Wire.DecodeError` on invalid input."
  @spec decode!(binary()) :: message()
  def decode!(message) when is_binary(message) do
    case decode(message) do
      {:ok, decoded} -> decoded
      {:error, reason} -> raise DecodeError, message: reason
    end
  end

  @doc "Encodes a message without validating it against any segment definition."
  @spec encode(message()) :: binary()
  def encode(message) when is_list(message) do
    message
    |> Enum.map(&encode_segment/1)
    |> IO.iodata_to_binary()
  end

  @doc "Escapes a text value so it can be used as a data element."
  @spec escape(binary()) :: binary()
  def escape(value) when is_binary(value) do
    for <<byte <- value>>, into: "", do: escape_byte(byte)
  end

  ## Tokenizer

  defp tokenize(<<>>, acc, []), do: {:ok, Enum.reverse(acc)}
  defp tokenize(<<>>, acc, buffer), do: {:ok, Enum.reverse([{:text, flush(buffer)} | acc])}

  defp tokenize(<<??, byte, rest::binary>>, acc, buffer)
       when byte in ~c"+:'@?" do
    tokenize(rest, acc, [byte | buffer])
  end

  defp tokenize(<<??, _byte, _rest::binary>>, _acc, _buffer) do
    {:error, "invalid escape sequence"}
  end

  defp tokenize(<<??>>, _acc, _buffer), do: {:error, "dangling escape"}

  defp tokenize(<<separator, rest::binary>>, acc, buffer)
       when separator in ~c"+:'" do
    acc = push_text(acc, buffer)

    token =
      case separator do
        ?+ -> :plus
        ?: -> :colon
        ?' -> :apostrophe
      end

    tokenize(rest, [token | acc], [])
  end

  defp tokenize(<<?@, rest::binary>>, acc, buffer) do
    acc = push_text(acc, buffer)

    with {:ok, length, data} <- take_length(rest, 0),
         {:ok, payload, rest} <- take_bytes(data, length) do
      tokenize(rest, [{:binary, payload} | acc], [])
    end
  end

  defp tokenize(<<byte, rest::binary>>, acc, buffer) do
    tokenize(rest, acc, [byte | buffer])
  end

  defp take_length(<<?@, rest::binary>>, length), do: {:ok, length, rest}

  defp take_length(<<digit, rest::binary>>, length) when digit in ?0..?9 do
    take_length(rest, length * 10 + digit - ?0)
  end

  defp take_length(_rest, _length), do: {:error, "invalid binary length"}

  defp take_bytes(data, length) when byte_size(data) >= length do
    <<payload::binary-size(^length), rest::binary>> = data
    {:ok, payload, rest}
  end

  defp take_bytes(_data, _length), do: {:error, "binary data truncated"}

  defp push_text(acc, []), do: acc
  defp push_text(acc, buffer), do: [{:text, flush(buffer)} | acc]

  defp flush(buffer), do: buffer |> Enum.reverse() |> IO.iodata_to_binary()

  ## Segment parser

  defp split_segments(tokens) do
    do_split_segments(tokens, [])
  end

  defp do_split_segments([], acc), do: {:ok, Enum.reverse(acc)}

  defp do_split_segments(tokens, acc) do
    case split_at_apostrophe(tokens, []) do
      {:ok, segment_tokens, rest} ->
        do_split_segments(rest, [parse_segment(segment_tokens) | acc])

      :error ->
        {:error, "unterminated segment"}
    end
  end

  defp split_at_apostrophe([], _acc), do: :error
  defp split_at_apostrophe([:apostrophe | rest], acc), do: {:ok, Enum.reverse(acc), rest}
  defp split_at_apostrophe([token | rest], acc), do: split_at_apostrophe(rest, [token | acc])

  defp parse_segment([]), do: []

  defp parse_segment(tokens) do
    tokens
    |> split_on(:plus)
    |> Enum.map(&parse_element/1)
  end

  defp split_on(tokens, separator) do
    do_split_on(tokens, separator, [], [])
  end

  defp do_split_on([], _separator, current, acc) do
    Enum.reverse([Enum.reverse(current) | acc])
  end

  defp do_split_on([separator | rest], separator, current, acc) do
    do_split_on(rest, separator, [], [Enum.reverse(current) | acc])
  end

  defp do_split_on([token | rest], separator, current, acc) do
    do_split_on(rest, separator, [token | current], acc)
  end

  defp parse_element([]), do: ""

  defp parse_element(tokens) do
    values =
      tokens
      |> split_on(:colon)
      |> Enum.map(&parse_scalar/1)

    case values do
      [value] -> value
      values -> values
    end
  end

  defp parse_scalar([]), do: ""
  defp parse_scalar([{:text, text}]), do: text
  defp parse_scalar([{:binary, data}]), do: {:binary, data}

  ## Serializer

  defp encode_segment(segment) when is_list(segment) do
    [Enum.map_intersperse(segment, "+", &encode_element/1), "'"]
  end

  defp encode_element(element) when is_list(element) do
    Enum.map_intersperse(element, ":", &encode_element/1)
  end

  defp encode_element({:binary, data}) when is_binary(data) do
    ["@", Integer.to_string(byte_size(data)), "@", data]
  end

  defp encode_element(nil), do: ""
  defp encode_element(text) when is_binary(text), do: escape(text)

  defp escape_byte(??), do: "??"
  defp escape_byte(?+), do: "?+"
  defp escape_byte(?:), do: "?:"
  defp escape_byte(?'), do: "?'"
  defp escape_byte(?@), do: "?@"
  defp escape_byte(byte), do: <<byte>>
end
