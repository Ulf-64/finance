defmodule Finance.Exports.Camt053 do
  @moduledoc """
  Renders statements as ISO 20022 camt.053.001.02 (bank-to-customer
  statement), the version most German banks and finance tools exchange.

  One `<Stmt>` per account with a `PRCD` (opening) and `CLBD` (closing)
  balance. Each transaction becomes one booked `<Ntry>` with a single
  `<TxDtls>` carrying references, counterparty and remittance information.
  """

  import Finance.Exports.Xml, only: [el: 2, escape: 1]

  alias Finance.Exports.Statement

  @name_max 70
  @ustrd_max 140

  @doc "Renders `statements` as a camt.053 document. `now` is the creation timestamp."
  @spec export([Statement.t()], DateTime.t()) :: binary()
  def export(statements, %DateTime{} = now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)
    stamp = Calendar.strftime(now, "%Y%m%d%H%M%S")

    IO.iodata_to_binary([
      ~s|<?xml version="1.0" encoding="UTF-8"?>\n|,
      ~s|<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02" |,
      ~s|xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">|,
      "<BkToCstmrStmt>",
      "<GrpHdr>",
      el("MsgId", "FINANCE-" <> stamp),
      el("CreDtTm", DateTime.to_iso8601(now)),
      "</GrpHdr>",
      statements |> Enum.with_index(1) |> Enum.map(&statement(&1, stamp, now)),
      "</BkToCstmrStmt></Document>\n"
    ])
  end

  defp statement({%Statement{} = s, index}, stamp, now) do
    [
      "<Stmt>",
      el("Id", "#{stamp}-#{index}"),
      el("ElctrncSeqNb", Integer.to_string(index)),
      el("CreDtTm", DateTime.to_iso8601(now)),
      "<FrToDt>",
      el("FrDtTm", Date.to_iso8601(s.from) <> "T00:00:00"),
      el("ToDtTm", Date.to_iso8601(s.to) <> "T23:59:59"),
      "</FrToDt>",
      "<Acct>",
      account_id(s.iban),
      el("Ccy", s.currency),
      "</Acct>",
      balance("PRCD", s.opening, Date.add(s.from, -1), s.currency),
      balance("CLBD", s.closing, s.to, s.currency),
      Enum.map(s.transactions, &entry(&1, s.currency)),
      "</Stmt>"
    ]
  end

  defp account_id(nil), do: ["<Id><Othr>", el("Id", "UNASSIGNED"), "</Othr></Id>"]
  defp account_id(iban), do: ["<Id>", el("IBAN", iban), "</Id>"]

  defp balance(code, amount, date, currency) do
    [
      "<Bal><Tp><CdOrPrtry>",
      el("Cd", code),
      "</CdOrPrtry></Tp>",
      amount(amount, currency),
      el("CdtDbtInd", indicator(amount)),
      "<Dt>",
      el("Dt", Date.to_iso8601(date)),
      "</Dt></Bal>"
    ]
  end

  defp entry(t, currency) do
    {swift, gvc} = Statement.type_codes(t)

    [
      "<Ntry>",
      amount(t.amount, currency),
      el("CdtDbtInd", indicator(t.amount)),
      "<Sts>BOOK</Sts>",
      "<BookgDt>",
      el("Dt", Date.to_iso8601(t.booking_date)),
      "</BookgDt>",
      "<ValDt>",
      el("Dt", Date.to_iso8601(t.value_date || t.booking_date)),
      "</ValDt>",
      el("AcctSvcrRef", Integer.to_string(t.id)),
      "<BkTxCd><Prtry>",
      el("Cd", "N#{swift}+#{gvc}"),
      el("Issr", "ZKA"),
      "</Prtry></BkTxCd>",
      "<NtryDtls><TxDtls>",
      references(t),
      related_parties(t),
      remittance(t.purpose),
      "</TxDtls></NtryDtls>",
      el("AddtlNtryInf", t.transaction_type),
      "</Ntry>"
    ]
  end

  defp references(t) do
    [
      "<Refs>",
      el("EndToEndId", t.end_to_end_reference || "NOTPROVIDED"),
      el("MndtId", t.mandate_reference),
      "</Refs>"
    ]
  end

  # The counterparty is the creditor of outgoing and the debtor of incoming money.
  defp related_parties(t) do
    name = t |> Statement.counterparty() |> truncate(@name_max)

    if is_nil(name) and is_nil(t.iban) do
      []
    else
      role = if Decimal.negative?(t.amount), do: "Cdtr", else: "Dbtr"

      [
        "<RltdPties>",
        "<#{role}>",
        el("Nm", name),
        creditor_scheme_id(role, t.creditor_id),
        "</#{role}>",
        party_account(role, t.iban),
        "</RltdPties>"
      ]
    end
  end

  defp creditor_scheme_id("Cdtr", id) when is_binary(id) do
    [
      "<Id><PrvtId><Othr>",
      el("Id", id),
      "<SchmeNm><Prtry>SEPA</Prtry></SchmeNm>",
      "</Othr></PrvtId></Id>"
    ]
  end

  defp creditor_scheme_id(_role, _id), do: []

  defp party_account(_role, nil), do: []

  defp party_account(role, iban),
    do: ["<#{role}Acct><Id>", el("IBAN", iban), "</Id></#{role}Acct>"]

  defp remittance(nil), do: []
  defp remittance(""), do: []

  defp remittance(purpose) do
    lines =
      purpose
      |> String.graphemes()
      |> Enum.chunk_every(@ustrd_max)
      |> Enum.map(&el("Ustrd", Enum.join(&1)))

    ["<RmtInf>", lines, "</RmtInf>"]
  end

  defp amount(%Decimal{} = d, currency),
    do: [~s|<Amt Ccy="|, escape(currency), ~s|">|, Statement.abs_amount(d), "</Amt>"]

  defp indicator(%Decimal{} = d), do: if(Decimal.negative?(d), do: "DBIT", else: "CRDT")

  defp truncate(nil, _max), do: nil
  defp truncate(s, max), do: String.slice(s, 0, max)
end
