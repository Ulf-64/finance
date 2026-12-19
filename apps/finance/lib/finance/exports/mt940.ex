defmodule Finance.Exports.Mt940 do
  @moduledoc """
  Renders statements as SWIFT MT940 in the German banking flavour (DK format):
  one message per account, `:86:` structured with a GVC and `?xx` subfields.

  Text is reduced to the SWIFT character set: umlauts are transliterated,
  everything else outside the set becomes a space. `?` is removed because it
  separates the `:86:` subfields. Lines end with CRLF and are wrapped at 65
  characters.
  """

  alias Finance.Exports.Statement

  @line_max 65
  @sub_max 27

  @doc "Renders `statements` as an MT940 file."
  @spec export([Statement.t()]) :: binary()
  def export(statements) do
    statements
    |> Enum.with_index(1)
    |> Enum.map(&message/1)
    |> IO.iodata_to_binary()
  end

  defp message({%Statement{} = s, index}) do
    lines =
      [
        ":20:STARTUMS",
        ":25:" <> (s.iban || "UNASSIGNED"),
        ":28C:" <> String.pad_leading(Integer.to_string(index), 5, "0"),
        ":60F:" <> balance(s.opening, Date.add(s.from, -1), s.currency)
      ] ++
        Enum.flat_map(s.transactions, &entry/1) ++
        [":62F:" <> balance(s.closing, s.to, s.currency), "-"]

    Enum.map(lines, &[&1, "\r\n"])
  end

  defp balance(amount, date, currency) do
    mark(amount) <> yymmdd(date) <> currency <> amount(amount)
  end

  defp entry(t) do
    {swift, gvc} = Statement.type_codes(t)
    value_date = t.value_date || t.booking_date

    line61 =
      ":61:" <>
        yymmdd(value_date) <>
        Calendar.strftime(t.booking_date, "%m%d") <>
        mark(t.amount) <>
        amount(t.amount) <>
        "N" <> swift <> reference(t.customer_reference)

    [line61 | wrap(":86:" <> details(t, gvc))]
  end

  # :86: — GVC, ?00 posting text, ?20–?29/?60–?63 purpose, ?31 IBAN, ?32/?33 name.
  defp details(t, gvc) do
    purpose_lines =
      [
        t.end_to_end_reference && "EREF+" <> t.end_to_end_reference,
        t.mandate_reference && "MREF+" <> t.mandate_reference,
        t.creditor_id && "CRED+" <> t.creditor_id,
        t.purpose && "SVWZ+" <> t.purpose
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> sanitize()
      |> chunk(@sub_max)
      |> Enum.take(14)

    purpose_fields =
      Enum.zip(~w(20 21 22 23 24 25 26 27 28 29 60 61 62 63), purpose_lines)

    name_fields =
      t
      |> Statement.counterparty()
      |> sanitize()
      |> chunk(@sub_max)
      |> Enum.take(2)
      |> then(&Enum.zip(~w(32 33), &1))

    fields =
      [{"00", t.transaction_type |> sanitize() |> String.slice(0, @sub_max)}] ++
        purpose_fields ++
        [{"31", sanitize(t.iban)}] ++
        name_fields

    [gvc | for({code, value} <- fields, value != "", do: "?" <> code <> value)]
    |> Enum.join()
  end

  defp reference(nil), do: "NONREF"

  defp reference(ref) do
    case ref |> sanitize() |> String.replace(" ", "") |> String.slice(0, 16) do
      "" -> "NONREF"
      ref -> ref
    end
  end

  defp mark(%Decimal{} = d), do: if(Decimal.negative?(d), do: "D", else: "C")

  defp amount(%Decimal{} = d), do: d |> Statement.abs_amount() |> String.replace(".", ",")

  defp yymmdd(%Date{} = d), do: Calendar.strftime(d, "%y%m%d")

  @transliterations [
    {"Ä", "AE"},
    {"Ö", "OE"},
    {"Ü", "UE"},
    {"ä", "ae"},
    {"ö", "oe"},
    {"ü", "ue"},
    {"ß", "ss"}
  ]

  # Restricts text to the SWIFT X character set (minus `?`).
  defp sanitize(nil), do: ""

  defp sanitize(text) do
    @transliterations
    |> Enum.reduce(text, fn {from, to}, acc -> String.replace(acc, from, to) end)
    |> String.normalize(:nfd)
    |> String.replace(~r/[^A-Za-z0-9\/\-:().,'+ ]/u, fn char ->
      if char =~ ~r/\p{Mn}/u, do: "", else: " "
    end)
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp chunk("", _size), do: []

  defp chunk(text, size) do
    text
    |> String.graphemes()
    |> Enum.chunk_every(size)
    |> Enum.map(&Enum.join/1)
  end

  defp wrap(line), do: chunk(line, @line_max)
end
