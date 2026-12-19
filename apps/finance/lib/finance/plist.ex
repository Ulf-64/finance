defmodule Finance.Plist do
  @moduledoc """
  Decodes XML property lists.

  MoneyMoney's AppleScript exports (`export transactions … as "plist"`,
  `export accounts`, `export portfolio`) are XML property lists. Only that
  form is supported — the binary variant is not produced by those commands.

  The decoder returns plain Elixir terms: dictionaries become maps with string
  keys, arrays become lists, `<date>` stays an ISO 8601 string (parsing it is
  the caller's job, since it carries the timezone), and `<data>` is base64
  decoded.

  Implemented on top of a small tokenizer instead of `:xmerl`: property lists
  have no mixed content, and `:xmerl_scan.string/2` only accepts Latin-1 byte
  input, which mangles UTF-8 payees such as "Bäcker".
  """

  # Property lists have no mixed content: every chunk is either a tag or text.
  @chunk_pattern ~r/<[^>]*>|[^<]+/s

  @elements ~w(plist dict array string key date integer real data true false)

  @spec decode(binary()) :: {:ok, term()} | {:error, :invalid_plist}
  def decode(binary) when is_binary(binary) do
    case parse(tokenize(binary)) do
      {value, []} -> {:ok, value}
      _ -> {:error, :invalid_plist}
    end
  rescue
    _ -> {:error, :invalid_plist}
  end

  ## Tokenizer

  defp tokenize(binary) do
    binary
    |> String.replace(~r/<\?xml.*?\?>/s, "")
    |> String.replace(~r/<!--.*?-->/s, "")
    |> String.replace(~r/<!DOCTYPE[^>]*>/s, "")
    |> then(&Regex.scan(@chunk_pattern, &1))
    |> Enum.flat_map(fn [chunk] -> token(chunk) end)
  end

  defp token("<" <> rest) do
    inner = rest |> String.trim_trailing(">") |> String.trim()

    cond do
      inner == "" -> []
      String.starts_with?(inner, "/") -> tag(:close, inner, "/")
      String.ends_with?(inner, "/") -> tag(:empty, inner, "/")
      true -> tag(:open, inner, nil)
    end
  end

  defp token(text), do: text_token(text)

  defp tag(kind, inner, marker) do
    name =
      inner
      |> String.trim_leading(marker || "/")
      |> String.split(~r/\s+/, parts: 2)
      |> hd()
      |> String.trim_trailing("/")

    if name in @elements, do: [{kind, name}], else: []
  end

  defp text_token(text) do
    text = unescape(text)
    if String.trim(text) == "", do: [], else: [{:text, text}]
  end

  ## Parser

  defp parse([{:open, "plist"} | rest]) do
    {value, rest} = parse(rest)
    {value, drop_close(rest)}
  end

  defp parse([{:open, "dict"} | rest]), do: parse_dict(rest, %{})
  defp parse([{:open, "array"} | rest]), do: parse_array(rest, [])
  defp parse([{:open, "string"} | rest]), do: parse_text(rest)
  defp parse([{:open, "key"} | rest]), do: parse_text(rest)
  defp parse([{:open, "date"} | rest]), do: parse_text(rest)

  defp parse([{:open, "integer"} | rest]) do
    {text, rest} = parse_text(rest)
    {to_integer(text), rest}
  end

  defp parse([{:open, "real"} | rest]) do
    {text, rest} = parse_text(rest)
    {to_float(text), rest}
  end

  defp parse([{:open, "data"} | rest]) do
    {text, rest} = parse_text(rest)

    case Base.decode64(String.replace(text, ~r/\s/, "")) do
      {:ok, data} -> {data, rest}
      :error -> {"", rest}
    end
  end

  defp parse([{:empty, "true"} | rest]), do: {true, rest}
  defp parse([{:empty, "false"} | rest]), do: {false, rest}

  # Unknown or malformed chunks are skipped; one unexpected element should not
  # discard the rest of the document.
  defp parse([_ignored | rest]), do: {nil, rest}
  defp parse([]), do: {nil, []}

  defp parse_dict([{:close, "dict"} | rest], acc), do: {acc, rest}

  defp parse_dict([{:open, "key"} | rest], acc) do
    {key, rest} = parse_text(rest)
    {value, rest} = parse(rest)
    parse_dict(rest, Map.put(acc, key, value))
  end

  defp parse_dict([_ignored | rest], acc), do: parse_dict(rest, acc)
  defp parse_dict([], acc), do: {acc, []}

  defp parse_array([{:close, "array"} | rest], acc), do: {Enum.reverse(acc), rest}

  defp parse_array(rest, acc) do
    case parse(rest) do
      {nil, [_ignored | rest]} -> parse_array(rest, acc)
      {value, rest} -> parse_array(rest, [value | acc])
    end
  end

  defp parse_text(rest), do: parse_text(rest, "")

  defp parse_text([{:text, text} | rest], acc), do: parse_text(rest, acc <> text)
  defp parse_text([{:close, _name} | rest], acc), do: {acc, rest}
  defp parse_text([_ignored | rest], acc), do: parse_text(rest, acc)
  defp parse_text([], acc), do: {acc, []}

  defp drop_close([{:close, "plist"} | rest]), do: rest
  defp drop_close(rest), do: rest

  defp to_integer(text) do
    case Integer.parse(text) do
      {value, ""} -> value
      _ -> 0
    end
  end

  # `<real>` may hold a whole number ("10"), which `String.to_float/1` rejects.
  defp to_float(text) do
    case Float.parse(text) do
      {value, ""} -> value
      _ -> to_integer(text) * 1.0
    end
  end

  ## Entities

  defp unescape(text) do
    text
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
    |> unescape_numeric()
  end

  defp unescape_numeric(text) do
    Regex.replace(~r/&#(x[0-9a-fA-F]+|[0-9]+);/, text, fn _, code ->
      {digits, base} =
        if String.starts_with?(code, "x") do
          {String.trim_leading(code, "x"), 16}
        else
          {code, 10}
        end

      try do
        <<String.to_integer(digits, base)::utf8>>
      rescue
        _ -> ""
      end
    end)
  end
end
