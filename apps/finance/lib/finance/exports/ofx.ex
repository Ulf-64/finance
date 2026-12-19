defmodule Finance.Exports.Ofx do
  @moduledoc """
  Renders statements as OFX 2.1.1 (XML, UTF-8): one `STMTTRNRS` per account.

  The bank id is the German BLZ taken from a `DE` IBAN; the account id is the
  IBAN itself. `FITID` is the internal transaction id, which stays stable
  across repeated exports so importers can deduplicate.
  """

  import Finance.Exports.Xml, only: [el: 2]

  alias Finance.Exports.Statement

  @name_max 32
  @memo_max 255

  @doc "Renders `statements` as an OFX document. `now` is the server timestamp."
  @spec export([Statement.t()], DateTime.t()) :: binary()
  def export(statements, %DateTime{} = now \\ DateTime.utc_now()) do
    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8" standalone="no"?>\n|,
      ~s|<?OFX OFXHEADER="200" VERSION="211" SECURITY="NONE" OLDFILEUID="NONE" NEWFILEUID="NONE"?>\n|,
      "<OFX>",
      "<SIGNONMSGSRSV1><SONRS><STATUS><CODE>0</CODE><SEVERITY>INFO</SEVERITY></STATUS>",
      el("DTSERVER", Calendar.strftime(now, "%Y%m%d%H%M%S")),
      "<LANGUAGE>GER</LANGUAGE></SONRS></SIGNONMSGSRSV1>",
      "<BANKMSGSRSV1>",
      statements |> Enum.with_index(1) |> Enum.map(&statement/1),
      "</BANKMSGSRSV1></OFX>\n"
    ])
  end

  defp statement({%Statement{} = s, index}) do
    [
      "<STMTTRNRS>",
      el("TRNUID", Integer.to_string(index)),
      "<STATUS><CODE>0</CODE><SEVERITY>INFO</SEVERITY></STATUS>",
      "<STMTRS>",
      el("CURDEF", s.currency),
      "<BANKACCTFROM>",
      el("BANKID", bank_id(s.iban)),
      el("ACCTID", s.iban || "UNASSIGNED"),
      "<ACCTTYPE>CHECKING</ACCTTYPE>",
      "</BANKACCTFROM>",
      "<BANKTRANLIST>",
      el("DTSTART", date(s.from)),
      el("DTEND", date(s.to)),
      Enum.map(s.transactions, &transaction/1),
      "</BANKTRANLIST>",
      "<LEDGERBAL>",
      el("BALAMT", amount(s.closing)),
      el("DTASOF", date(s.to)),
      "</LEDGERBAL>",
      "</STMTRS></STMTTRNRS>"
    ]
  end

  defp transaction(t) do
    [
      "<STMTTRN>",
      el("TRNTYPE", trntype(t)),
      el("DTPOSTED", date(t.booking_date)),
      el("DTAVAIL", t.value_date && date(t.value_date)),
      el("TRNAMT", amount(t.amount)),
      el("FITID", Integer.to_string(t.id)),
      el("NAME", t |> Statement.counterparty() |> truncate(@name_max)),
      bank_account_to(t.iban),
      el("MEMO", truncate(t.purpose, @memo_max)),
      "</STMTTRN>"
    ]
  end

  defp trntype(t) do
    cond do
      Statement.direct_debit?(t) -> "DIRECTDEBIT"
      Decimal.negative?(t.amount) -> "DEBIT"
      true -> "CREDIT"
    end
  end

  defp bank_account_to(nil), do: []

  defp bank_account_to(iban) do
    [
      "<BANKACCTTO>",
      el("BANKID", bank_id(iban)),
      el("ACCTID", iban),
      "<ACCTTYPE>CHECKING</ACCTTYPE>",
      "</BANKACCTTO>"
    ]
  end

  # BANKID is required; German IBANs carry the BLZ at positions 5–12.
  defp bank_id("DE" <> <<_check::binary-size(2), blz::binary-size(8), _::binary>>), do: blz
  defp bank_id(_), do: "00000000"

  defp date(%Date{} = d), do: Calendar.strftime(d, "%Y%m%d")

  defp amount(%Decimal{} = d), do: d |> Decimal.round(2) |> Decimal.to_string(:normal)

  defp truncate(nil, _max), do: nil
  defp truncate(s, max), do: String.slice(s, 0, max)
end
