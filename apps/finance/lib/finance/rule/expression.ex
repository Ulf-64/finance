defmodule Finance.Rule.Expression do
  @moduledoc """
  Parser and evaluator for categorization rules in MoneyMoney syntax
  (https://moneymoney.app/categorization).

  ## Syntax

    * Plain words match whole words, case-insensitive; umlauts are folded to
      `ae`/`oe`/`ue` (and `ß` to `ss`). `*` matches any word part, `?` a single
      character: `Blumen*`, `*AMZN*`.
    * A word containing punctuation (`EC-Karte`, `SPK.*`) is matched against
      whitespace-separated words; otherwise words are split on punctuation too.
    * `"Bahn AG"` matches consecutive words.
    * `/GA NR[0-9]{8}/` is a case-insensitive regular expression.
    * Field keys restrict the search: `name:` (payee and payer), `payee:`,
      `payer:`, `purpose:`, `comment:`, `booking_text:`, `reference:`,
      `mandate:`, `creditor_id:`, `currency:`, `remote_account:`,
      `local_account:`. Without a key, payee, payer and purpose are searched.
      Account-like keys (`remote_account:`, `local_account:`, `creditor_id:`,
      `currency:`) compare the whole value, ignoring spaces. `local_account:`
      matches the own account's IBAN or its name.
    * `amount` with `=`, `==`, `!=`, `<`, `>`, `<=`, `>=` and a number with
      decimal comma or dot: `amount>0,00`, `amount < -50`.
    * `AND`, `OR`, `NOT` (uppercase) and brackets. `NOT` binds tightest, then
      `AND`, then `OR`. Adjacent terms without an operator are AND-combined.

  `payee:`/`payer:` and the implicit AND are additions of this app; the rest
  follows the MoneyMoney documentation.
  """

  alias Finance.Transaction

  @type ast ::
          {:and, [ast]}
          | {:or, [ast]}
          | {:not, ast}
          | {:text, key :: String.t() | nil, pattern}
          | {:amount, op :: String.t(), Decimal.t()}

  @typep pattern ::
           {:words, [Regex.t()], punctuated? :: boolean()}
           | {:whole, Regex.t()}
           | {:regex, Regex.t()}

  @keys ~w(name payee payer purpose comment booking_text reference mandate creditor_id currency remote_account local_account)
  @whole_value_keys ~w(remote_account local_account creditor_id currency)
  @amount_ops ~w(== != <= >= = < >)

  @doc """
  Parses `source` into an AST. Returns `{:error, message}` with a German,
  user-facing message on invalid input.
  """
  @spec parse(String.t()) :: {:ok, ast} | {:error, String.t()}
  def parse(source) when is_binary(source) do
    with {:ok, tokens} <- tokenize(source, []),
         {:ok, ast, []} <- parse_or(tokens) do
      {:ok, ast}
    else
      {:ok, _ast, [token | _]} -> {:error, "Unerwartetes #{describe(token)}"}
      {:error, _} = error -> error
    end
  end

  @doc """
  Evaluates a parsed expression against a transaction. `local_account:` needs
  the transaction's `:account` association loaded.
  """
  @spec matches?(ast, Transaction.t()) :: boolean()
  def matches?({:and, nodes}, tx), do: Enum.all?(nodes, &matches?(&1, tx))
  def matches?({:or, nodes}, tx), do: Enum.any?(nodes, &matches?(&1, tx))
  def matches?({:not, node}, tx), do: not matches?(node, tx)

  def matches?({:amount, op, value}, %{amount: %Decimal{} = amount}),
    do: compare(op, Decimal.compare(amount, value))

  def matches?({:amount, _op, _value}, _tx), do: false

  def matches?({:text, key, pattern}, tx) do
    key
    |> field_values(tx)
    |> Enum.any?(&value_match?(pattern, &1))
  end

  ## Tokenizer

  defp tokenize(input, acc) do
    input = String.trim_leading(input)

    cond do
      input == "" ->
        {:ok, Enum.reverse(acc)}

      String.starts_with?(input, "(") ->
        tokenize(rest(input, 1), [:lparen | acc])

      String.starts_with?(input, ")") ->
        tokenize(rest(input, 1), [:rparen | acc])

      amount_start?(input) ->
        with {:ok, token, rest} <- read_amount(input), do: tokenize(rest, [token | acc])

      true ->
        with {:ok, token, rest} <- read_term(input), do: tokenize(rest, [token | acc])
    end
  end

  defp rest(input, n), do: binary_part(input, n, byte_size(input) - n)

  defp amount_start?(input), do: Regex.match?(~r/\Aamount\s*(==|!=|<=|>=|=|<|>)/, input)

  defp read_amount(input) do
    case Regex.run(
           ~r/\Aamount\s*(==|!=|<=|>=|=|<|>)\s*([+-]?\d+(?:[.,]\d+)?)(?=[\s()]|\z)/,
           input
         ) do
      [whole, op, number] ->
        value = number |> String.replace(",", ".") |> Decimal.new()
        {:ok, {:amount, op, value}, rest(input, byte_size(whole))}

      nil ->
        {:error, "Ungültiger Betragsvergleich – erwartet z. B. amount<-50 oder amount>0,00"}
    end
  end

  # A term is a quoted phrase, a regex, a bare word, or `key:` directly
  # followed by one of them.
  defp read_term(input) do
    case Regex.run(~r/\A([a-z_]+):/, input) do
      [prefix, key] when key in @keys ->
        case read_value(rest(input, byte_size(prefix))) do
          {:ok, value, rest} ->
            {:ok, {:term, key, value}, rest}

          {:error, :no_value} ->
            {:error, "Nach „#{key}:“ fehlt ein Suchbegriff (ohne Leerzeichen)"}

          error ->
            error
        end

      _ ->
        case read_value(input) do
          {:ok, {:word, word}, rest} -> keyword_or_word(word, rest)
          {:ok, value, rest} -> {:ok, {:term, nil, value}, rest}
          error -> error
        end
    end
  end

  defp keyword_or_word("AND", rest), do: {:ok, :and, rest}
  defp keyword_or_word("OR", rest), do: {:ok, :or, rest}
  defp keyword_or_word("NOT", rest), do: {:ok, :not, rest}
  defp keyword_or_word(word, rest), do: {:ok, {:term, nil, {:word, word}}, rest}

  # Reads a single value directly at the start of `input` (no leading space).
  defp read_value(<<"\"", rest::binary>>) do
    with {:ok, text, rest} <- read_delimited(rest, "\"", "") do
      if String.trim(text) == "",
        do: {:error, "Leere Anführungszeichen"},
        else: {:ok, {:phrase, text}, rest}
    end
  end

  defp read_value(<<"/", rest::binary>>) do
    with {:ok, source, rest} <- read_delimited(rest, "/", "") do
      case Regex.compile(source, "iu") do
        {:ok, regex} -> {:ok, {:regex, regex}, rest}
        {:error, {reason, _}} -> {:error, "Ungültiger regulärer Ausdruck: #{reason}"}
      end
    end
  end

  defp read_value(input) do
    case Regex.run(~r/\A[^\s()"]+/u, input) do
      [word] -> {:ok, {:word, word}, rest(input, byte_size(word))}
      nil -> {:error, :no_value}
    end
  end

  # Reads up to the closing `delim`. A backslash always consumes the next
  # character: `\` + delimiter yields the delimiter. In a quoted string `\\`
  # yields one backslash; in a regex every other pair is kept as is for the
  # regex engine.
  defp read_delimited("", "\"", _acc), do: {:error, "Anführungszeichen nicht geschlossen"}
  defp read_delimited("", "/", _acc), do: {:error, "Regulärer Ausdruck nicht mit „/“ geschlossen"}

  defp read_delimited(<<"\\", delim::binary-size(1), rest::binary>>, delim, acc),
    do: read_delimited(rest, delim, acc <> delim)

  defp read_delimited(<<"\\\\", rest::binary>>, "\"", acc),
    do: read_delimited(rest, "\"", acc <> "\\")

  defp read_delimited(<<"\\", char::utf8, rest::binary>>, "/", acc),
    do: read_delimited(rest, "/", acc <> "\\" <> <<char::utf8>>)

  defp read_delimited(<<delim::binary-size(1), rest::binary>>, delim, acc), do: {:ok, acc, rest}

  defp read_delimited(<<char::utf8, rest::binary>>, delim, acc),
    do: read_delimited(rest, delim, acc <> <<char::utf8>>)

  ## Parser — precedence NOT > AND > OR, implicit AND between terms

  defp parse_or(tokens) do
    with {:ok, first, rest} <- parse_and(tokens) do
      collect_or(rest, [first])
    end
  end

  defp collect_or([:or | tokens], acc) do
    with {:ok, node, rest} <- parse_and(tokens), do: collect_or(rest, [node | acc])
  end

  defp collect_or(tokens, [single]), do: {:ok, single, tokens}
  defp collect_or(tokens, acc), do: {:ok, {:or, Enum.reverse(acc)}, tokens}

  defp parse_and(tokens) do
    with {:ok, first, rest} <- parse_unary(tokens) do
      collect_and(rest, [first])
    end
  end

  defp collect_and([:and | tokens], acc) do
    with {:ok, node, rest} <- parse_unary(tokens), do: collect_and(rest, [node | acc])
  end

  # Implicit AND: the next token starts another term.
  defp collect_and([token | _] = tokens, acc) when token not in [:or, :rparen] do
    with {:ok, node, rest} <- parse_unary(tokens), do: collect_and(rest, [node | acc])
  end

  defp collect_and(tokens, [single]), do: {:ok, single, tokens}
  defp collect_and(tokens, acc), do: {:ok, {:and, Enum.reverse(acc)}, tokens}

  defp parse_unary([:not | tokens]) do
    with {:ok, node, rest} <- parse_unary(tokens), do: {:ok, {:not, node}, rest}
  end

  defp parse_unary([:lparen | tokens]) do
    case parse_or(tokens) do
      {:ok, node, [:rparen | rest]} -> {:ok, node, rest}
      {:ok, _node, _} -> {:error, "Klammer „(“ wird nicht geschlossen"}
      error -> error
    end
  end

  defp parse_unary([{:amount, _, _} = node | rest]), do: {:ok, node, rest}

  defp parse_unary([{:term, key, value} | rest]),
    do: {:ok, {:text, key, pattern(key, value)}, rest}

  defp parse_unary([]), do: {:error, "Ausdruck ist unvollständig"}
  defp parse_unary([token | _]), do: {:error, "Unerwartetes #{describe(token)}"}

  defp describe(:and), do: "„AND“"
  defp describe(:or), do: "„OR“"
  defp describe(:not), do: "„NOT“"
  defp describe(:lparen), do: "„(“"
  defp describe(:rparen), do: "„)“"
  defp describe(_), do: "Element"

  # Patterns are compiled once at parse time. Account-like keys compare the
  # whole value; everything else matches (a sequence of) words.
  defp pattern(_key, {:regex, regex}), do: {:regex, regex}

  defp pattern(key, {_kind, text}) when key in @whole_value_keys,
    do: {:whole, text |> compact() |> glob_regex()}

  defp pattern(_key, {_kind, text}) do
    text = normalize(text)
    punctuated? = punctuated?(text)

    words =
      if punctuated?,
        do: String.split(text, ~r/\s+/u, trim: true),
        else: String.split(text, ~r/[^\p{L}\p{N}*?]+/u, trim: true)

    {:words, Enum.map(words, &glob_regex/1), punctuated?}
  end

  ## Evaluation

  defp compare("<", :lt), do: true
  defp compare(">", :gt), do: true
  defp compare("<=", result), do: result in [:lt, :eq]
  defp compare(">=", result), do: result in [:gt, :eq]
  defp compare(op, :eq) when op in ["=", "=="], do: true
  defp compare("!=", result), do: result != :eq
  defp compare(op, _result) when op in @amount_ops, do: false

  defp field_values(key, tx) do
    key
    |> fields(tx)
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  defp fields(nil, tx), do: [tx.payee, tx.payer, tx.purpose]
  defp fields("name", tx), do: [tx.payee, tx.payer]
  defp fields("payee", tx), do: [tx.payee]
  defp fields("payer", tx), do: [tx.payer]
  defp fields("purpose", tx), do: [tx.purpose]
  defp fields("comment", tx), do: [tx.notes]
  defp fields("booking_text", tx), do: [tx.transaction_type]
  defp fields("reference", tx), do: [tx.end_to_end_reference]
  defp fields("mandate", tx), do: [tx.mandate_reference]
  defp fields("creditor_id", tx), do: [tx.creditor_id]
  defp fields("currency", tx), do: [tx.currency]
  defp fields("remote_account", tx), do: [tx.iban]
  # The own account by IBAN or by name, so `local_account:*Tagesgeld*` works
  # too; a name practically never looks like an IBAN.
  defp fields("local_account", %{account: %Finance.Account{iban: iban, name: name}}),
    do: [iban, name]

  defp fields("local_account", %{account: nil}), do: []

  defp fields("local_account", _tx),
    do: raise(ArgumentError, "local_account: needs the transaction's :account preloaded")

  defp value_match?({:regex, regex}, value), do: Regex.match?(regex, value)
  defp value_match?({:whole, regex}, value), do: Regex.match?(regex, compact(value))

  defp value_match?({:words, regexes, punctuated?}, value) do
    text = normalize(value)

    words =
      if punctuated?,
        do: String.split(text, ~r/\s+/u, trim: true),
        else: String.split(text, ~r/[^\p{L}\p{N}]+/u, trim: true)

    phrase_in?(words, regexes)
  end

  # True when the word regexes match consecutive words somewhere in `words`.
  defp phrase_in?(words, regexes) when length(words) < length(regexes), do: false

  defp phrase_in?([_ | tail] = words, regexes) do
    Enum.zip(words, regexes) |> Enum.all?(fn {word, regex} -> Regex.match?(regex, word) end) or
      phrase_in?(tail, regexes)
  end

  defp glob_regex(pattern) do
    body =
      pattern
      |> Regex.escape()
      |> String.replace("\\*", ".*")
      |> String.replace("\\?", ".")

    Regex.compile!("\\A" <> body <> "\\z", "u")
  end

  # A pattern with characters other than letters, digits and wildcards is
  # compared against whitespace-separated words, so `EC-Karte` stays one word.
  defp punctuated?(pattern), do: Regex.match?(~r/[^\p{L}\p{N}\s*?]/u, pattern)

  defp compact(text), do: text |> normalize() |> String.replace(~r/\s+/u, "")

  defp normalize(text) do
    text
    |> :unicode.characters_to_nfc_binary()
    |> String.downcase()
    |> String.replace(["ä", "ö", "ü", "ß"], fn
      "ä" -> "ae"
      "ö" -> "oe"
      "ü" -> "ue"
      "ß" -> "ss"
    end)
  end
end
