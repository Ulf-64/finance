defmodule Finance.Exports.Pain008 do
  @moduledoc """
  Exports draft collections as a SEPA pain.008.001.02 file.

  PSD2 payment initiation cannot submit direct debits, so the exported file is
  what the user uploads in online banking or hands to their bank. Collections
  are grouped into one `PmtInf` per creditor account, collection date, sequence
  type and scheme — the grouping pain.008 requires.
  """

  alias Finance.DirectDebits.Collection
  alias Finance.Exports.Xml

  @spec export([Collection.t()]) :: {:ok, binary()} | {:error, atom()}
  def export([]), do: {:error, :no_collections}

  def export(collections) do
    with :ok <- ensure_creditor_account(collections) do
      {:ok, document(collections)}
    end
  end

  defp ensure_creditor_account(collections) do
    if Enum.all?(collections, &(&1.account && is_binary(&1.account.iban))) do
      :ok
    else
      {:error, :missing_creditor_account}
    end
  end

  defp document(collections) do
    groups = group(collections)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    creditor = groups |> hd() |> elem(1) |> hd() |> Map.fetch!(:account)

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>),
      ~s(<Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.008.001.02">),
      "<CstmrDrctDbtInitn>",
      "<GrpHdr>",
      Xml.el("MsgId", message_id(now)),
      Xml.el("CreDtTm", DateTime.to_iso8601(now)),
      Xml.el("NbOfTxs", Integer.to_string(length(collections))),
      Xml.el("CtrlSum", total(collections)),
      "<InitgPty>",
      Xml.el("Nm", creditor_name(creditor)),
      "</InitgPty>",
      "</GrpHdr>",
      groups |> Enum.with_index(1) |> Enum.map(&pmt_inf(&1, now)),
      "</CstmrDrctDbtInitn>",
      "</Document>"
    ]
    |> IO.iodata_to_binary()
  end

  defp pmt_inf({{{_account_id, date, sequence, instrument}, collections}, index}, now) do
    account = hd(collections).account
    payment_info_id = "PMT-#{Date.to_iso8601(date)}-#{index}-#{now |> DateTime.to_unix()}"

    [
      "<PmtInf>",
      Xml.el("PmtInfId", payment_info_id),
      "<PmtMtd>DD</PmtMtd>",
      Xml.el("NbOfTxs", Integer.to_string(length(collections))),
      Xml.el("CtrlSum", total(collections)),
      "<PmtTpInf>",
      "<SvcLvl>",
      "<Cd>SEPA</Cd>",
      "</SvcLvl>",
      "<LclInstrm>",
      Xml.el("Cd", instrument),
      "</LclInstrm>",
      Xml.el("SeqTp", sequence),
      "</PmtTpInf>",
      Xml.el("ReqdColltnDt", Date.to_iso8601(date)),
      "<Cdtr>",
      Xml.el("Nm", creditor_name(account)),
      "</Cdtr>",
      "<CdtrAcct>",
      "<Id>",
      Xml.el("IBAN", account.iban),
      "</Id>",
      "</CdtrAcct>",
      "<ChrgBr>SLEV</ChrgBr>",
      "<CdtrSchmeId>",
      "<Id>",
      "<PrvtId>",
      "<Othr>",
      Xml.el("Id", hd(collections).creditor_id),
      "<SchmeNm>",
      "<Prtry>SEPA</Prtry>",
      "</SchmeNm>",
      "</Othr>",
      "</PrvtId>",
      "</Id>",
      "</CdtrSchmeId>",
      Enum.map(collections, &transaction/1),
      "</PmtInf>"
    ]
  end

  defp transaction(collection) do
    [
      "<DrctDbtTxInf>",
      "<PmtId>",
      Xml.el("EndToEndId", collection.end_to_end_id || "NOTPROVIDED"),
      "</PmtId>",
      ~s(<InstdAmt Ccy="),
      Xml.escape(collection.currency || "EUR"),
      ~s(">),
      amount(collection.amount),
      "</InstdAmt>",
      "<DrctDbtTx>",
      "<MndtRltdInf>",
      Xml.el("MndtId", collection.mandate_reference),
      Xml.el("DtOfSgntr", Date.to_iso8601(collection.mandate_date)),
      "</MndtRltdInf>",
      "</DrctDbtTx>",
      debtor_agent(collection),
      "<Dbtr>",
      Xml.el("Nm", collection.debtor_name),
      "</Dbtr>",
      "<DbtrAcct>",
      "<Id>",
      Xml.el("IBAN", collection.debtor_iban),
      "</Id>",
      "</DbtrAcct>",
      remittance(collection),
      "</DrctDbtTxInf>"
    ]
  end

  defp debtor_agent(%Collection{debtor_bic: bic}) when is_binary(bic) and bic != "" do
    [
      "<DbtrAgt>",
      "<FinInstnId>",
      Xml.el("BIC", bic),
      "</FinInstnId>",
      "</DbtrAgt>"
    ]
  end

  defp debtor_agent(_collection), do: []

  defp remittance(%Collection{remittance: nil}), do: []

  defp remittance(%Collection{remittance: remittance}) do
    ["<RmtInf>", Xml.el("Ustrd", remittance), "</RmtInf>"]
  end

  # One PmtInf per creditor account, execution date, sequence and scheme. A
  # day without collections has no entry in the sort key.
  defp group(collections) do
    collections
    |> Enum.group_by(&{&1.account_id, &1.collection_date, &1.sequence_type, &1.local_instrument})
    |> Enum.sort_by(fn {{_account_id, date, _sequence, _instrument}, _} ->
      Date.to_gregorian_days(date)
    end)
  end

  defp creditor_name(account), do: account.owner || account.name

  defp total(collections) do
    collections
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.amount))
    |> amount()
  end

  defp amount(nil), do: "0.00"

  defp amount(value) do
    value
    |> Decimal.round(2)
    |> Decimal.to_string(:normal)
    |> pad_decimals()
  end

  defp pad_decimals(value) do
    case String.split(value, ".") do
      [integer] -> integer <> ".00"
      [integer, decimals] -> integer <> "." <> String.pad_trailing(decimals, 2, "0")
    end
  end

  defp message_id(now) do
    suffix =
      :crypto.strong_rand_bytes(4)
      |> Base.encode16(case: :upper)

    "DM-#{Calendar.strftime(now, "%Y%m%d%H%M%S")}-#{suffix}"
  end
end
