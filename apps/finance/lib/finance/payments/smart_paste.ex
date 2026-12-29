defmodule Finance.Payments.SmartPaste do
  @moduledoc """
  Extracts transfer fields from free text, typically the bank details block
  of an invoice copied to the clipboard:

      Empfänger: E. Breuninger GmbH & Co.
      Bank: DZ-Bank Frankfurt
      IBAN: DE03 5006 0400 0000 1320 00
      BIC: GENODEFFXXX
      Verwendungszweck: DE248133510

  Name, amount and remittance are read from labelled lines (`Label: value`,
  `Label<TAB>value`, or the label alone with the value on the next line).
  IBAN and BIC are also found inside running text. An IBAN only counts when
  its check digits are valid, so the result is `:error` when the text holds
  no usable IBAN.
  """

  @max_text 10_000

  @name_labels ~w(Empfänger Zahlungsempfänger Empfängername Kontoinhaber Kontoinhaberin
                  Begünstigter Inhaber Name Payee Beneficiary Recipient) ++
                 ["Account holder", "Account name"]
  @remittance_labels ~w(Verwendungszweck Zahlungsreferenz Referenz Betreff Reference
                        Rechnungsnummer Rechnungsnr. Rechnungs-Nr.) ++
                       ["Payment reference", "Invoice number"]
  @amount_labels ~w(Rechnungsbetrag Gesamtbetrag Endbetrag Zahlbetrag Betrag Summe Amount Total) ++
                   ["Zu zahlen"]

  # IBAN lengths of the SEPA countries; other countries fall back to the
  # longest prefix with valid check digits.
  @iban_lengths %{
    "AD" => 24,
    "AT" => 20,
    "BE" => 16,
    "BG" => 22,
    "CH" => 21,
    "CY" => 28,
    "CZ" => 24,
    "DE" => 22,
    "DK" => 18,
    "EE" => 20,
    "ES" => 24,
    "FI" => 18,
    "FR" => 27,
    "GB" => 22,
    "GI" => 23,
    "GR" => 27,
    "HR" => 21,
    "HU" => 28,
    "IE" => 22,
    "IS" => 26,
    "IT" => 27,
    "LI" => 21,
    "LT" => 20,
    "LU" => 20,
    "LV" => 21,
    "MC" => 27,
    "MT" => 31,
    "NL" => 18,
    "NO" => 15,
    "PL" => 28,
    "PT" => 25,
    "RO" => 24,
    "SE" => 24,
    "SI" => 19,
    "SK" => 24,
    "SM" => 27,
    "VA" => 22
  }

  @doc """
  Parses `text` into transfer attributes with string keys (`creditor_name`,
  `creditor_iban`, `creditor_bic`, `amount`, `remittance`). Only recognised
  fields are present. Returns `:error` without a valid IBAN.
  """
  def parse(text) when is_binary(text) do
    text = String.slice(text, 0, @max_text)
    lines = text |> String.split(~r/\R/u) |> Enum.map(&String.trim/1)

    case find_iban(text) do
      nil ->
        :error

      iban ->
        attrs =
          %{
            "creditor_iban" => iban,
            "creditor_bic" => find_bic(text),
            "creditor_name" => lines |> labelled(@name_labels) |> limit(140),
            "remittance" => lines |> labelled(@remittance_labels) |> limit(140),
            "amount" => lines |> labelled(@amount_labels) |> parse_amount()
          }
          |> Map.reject(fn {_key, value} -> is_nil(value) end)

        {:ok, attrs}
    end
  end

  def parse(_text), do: :error

  # Lookahead, so a candidate swallowing the next words cannot hide an IBAN
  # that starts inside it.
  defp find_iban(text) do
    ~r/(?=\b([A-Z]{2}\d{2}(?: ?[A-Z0-9]){11,30}))/u
    |> Regex.scan(String.upcase(text))
    |> Enum.find_value(fn [_, candidate] ->
      candidate |> String.replace(" ", "") |> valid_prefix()
    end)
  end

  defp valid_prefix(<<country::binary-size(2), _::binary>> = compact) do
    lengths =
      case Map.fetch(@iban_lengths, country) do
        {:ok, length} -> [length]
        :error -> String.length(compact)..15//-1
      end

    Enum.find_value(lengths, &valid_iban(compact, &1))
  end

  defp valid_iban(compact, length) do
    iban = String.slice(compact, 0, length)
    if String.length(iban) == length and checksum_valid?(iban), do: iban
  end

  defp checksum_valid?(<<head::binary-size(4), rest::binary>>) do
    (rest <> head)
    |> String.to_charlist()
    |> Enum.map_join(fn
      c when c in ?0..?9 -> <<c>>
      c -> Integer.to_string(c - ?A + 10)
    end)
    |> String.to_integer()
    |> rem(97) == 1
  end

  defp find_bic(text) do
    case Regex.run(
           ~r/\b(?i:BIC|SWIFT)(?i:[ \/-]?(?:SWIFT|BIC|Code))?\s*[:\t ]\s*([A-Z]{6}[A-Z0-9]{2}(?:[A-Z0-9]{3})?)\b/u,
           text
         ) do
      [_, bic] -> bic
      nil -> nil
    end
  end

  # Value of the first line carrying one of `labels` (in priority order).
  defp labelled(lines, labels) do
    Enum.find_value(labels, fn label ->
      pattern = ~r/^#{Regex.escape(label)}\s*(?::|\t|$)\s*(.*)$/iu

      lines
      |> Enum.with_index()
      |> Enum.find_value(fn {line, index} -> line_value(pattern, line, lines, index) end)
    end)
  end

  defp line_value(pattern, line, lines, index) do
    case Regex.run(pattern, line) do
      [_, ""] -> next_value(lines, index)
      [_, value] -> value
      nil -> nil
    end
  end

  defp next_value(lines, index) do
    case Enum.at(lines, index + 1) do
      value when value not in [nil, ""] -> value
      _ -> nil
    end
  end

  defp limit(nil, _max), do: nil
  defp limit(value, max), do: String.slice(value, 0, max)

  # Accepts "1.234,56 €", "EUR 1,234.56", "89,90" and "89.90".
  defp parse_amount(nil), do: nil

  defp parse_amount(value) do
    with [number] <- Regex.run(~r/\d[\d.,' ]*/u, value),
         number =
           number
           |> String.replace([" ", "'"], "")
           |> String.trim_trailing(".")
           |> String.trim_trailing(","),
         {amount, ""} <- Decimal.parse(normalize_number(number)),
         true <- Decimal.gt?(amount, 0) do
      amount |> Decimal.round(2) |> Decimal.to_string(:normal)
    else
      _ -> nil
    end
  end

  defp normalize_number(number) do
    decimal_separator =
      case Regex.run(~r/[.,](\d{1,2})$/, number) do
        [match, _digits] -> String.first(match)
        nil -> nil
      end

    case decimal_separator do
      nil -> String.replace(number, [".", ","], "")
      "," -> number |> String.replace(".", "") |> String.replace(",", ".")
      "." -> String.replace(number, ",", "")
    end
  end
end
