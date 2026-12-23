defmodule FinTS.Sepa do
  @moduledoc """
  Builds a pain.001 customer credit transfer.

  SEPA normal transfers use the bank's `HISPAS` version (comdirect:
  `pain.001.003.03`); instant transfers use `pain.001.001.09` with
  `LclInstrm/INST`. The XML is generated directly; values are escaped.
  """

  @type payment :: %{
          required(:account_iban) => String.t(),
          required(:account_name) => String.t(),
          required(:creditor_iban) => String.t(),
          required(:creditor_name) => String.t(),
          required(:amount) => term(),
          optional(:account_bic) => String.t() | nil,
          optional(:creditor_bic) => String.t() | nil,
          optional(:currency) => String.t() | nil,
          optional(:remittance) => String.t() | nil,
          optional(:end_to_end_id) => String.t() | nil,
          optional(:requested_execution_date) => Date.t() | nil,
          optional(:instant) => boolean(),
          optional(:version) => String.t() | nil,
          optional(:message_id) => String.t() | nil,
          optional(:created_at) => DateTime.t() | nil
        }

  @normal_version "pain.001.003.03"
  @instant_version "pain.001.001.09"

  @doc "Returns the pain.001 version for a normal or instant transfer."
  @spec version(boolean()) :: String.t()
  def version(true), do: @instant_version
  def version(_instant), do: @normal_version

  @doc "Builds the pain.001 document."
  @spec pain_001(payment()) :: binary()
  def pain_001(payment) do
    payment = Map.new(payment)
    instant? = Map.get(payment, :instant, false)
    version = payment |> Map.get(:version) |> short_version(instant?)
    currency = Map.get(payment, :currency) || "EUR"
    amount = amount_string(Map.fetch!(payment, :amount))
    execution_date = Map.get(payment, :requested_execution_date) || default_date(instant?)
    message_id = Map.get(payment, :message_id) || message_id()
    created_at = Map.get(payment, :created_at) || DateTime.utc_now()

    local_instrument =
      if instant? do
        "<LclInstrm><Cd>INST</Cd></LclInstrm>"
      else
        ""
      end

    creditor_agent = agent("CdtrAgt", payment[:creditor_bic])

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="urn:iso:std:iso:20022:tech:xsd:#{version}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="urn:iso:std:iso:20022:tech:xsd:#{version} #{version}.xsd">
    <CstmrCdtTrfInitn>
    <GrpHdr>
    <MsgId>#{xml(message_id)}</MsgId>
    <CreDtTm>#{Calendar.strftime(created_at, "%Y-%m-%dT%H:%M:%S")}</CreDtTm>
    <NbOfTxs>1</NbOfTxs>
    <CtrlSum>#{amount}</CtrlSum>
    <InitgPty><Nm>#{xml(Map.fetch!(payment, :account_name))}</Nm></InitgPty>
    </GrpHdr>
    <PmtInf>
    <PmtInfId>#{xml(message_id)}-1</PmtInfId>
    <PmtMtd>TRF</PmtMtd>
    <BtchBookg>false</BtchBookg>
    <NbOfTxs>1</NbOfTxs>
    <CtrlSum>#{amount}</CtrlSum>
    <PmtTpInf><SvcLvl><Cd>SEPA</Cd></SvcLvl>#{local_instrument}</PmtTpInf>
    <ReqdExctnDt>#{Date.to_iso8601(execution_date)}</ReqdExctnDt>
    <Dbtr><Nm>#{xml(Map.fetch!(payment, :account_name))}</Nm></Dbtr>
    <DbtrAcct><Id><IBAN>#{xml(Map.fetch!(payment, :account_iban))}</IBAN></Id></DbtrAcct>
    #{agent("DbtrAgt", payment[:account_bic])}
    <ChrgBr>SLEV</ChrgBr>
    <CdtTrfTxInf>
    <PmtId><EndToEndId>#{xml(payment[:end_to_end_id] || "NOTPROVIDED")}</EndToEndId></PmtId>
    <Amt><InstdAmt Ccy="#{xml(currency)}">#{amount}</InstdAmt></Amt>
    #{creditor_agent}
    <Cdtr><Nm>#{xml(Map.fetch!(payment, :creditor_name))}</Nm></Cdtr>
    <CdtrAcct><Id><IBAN>#{xml(Map.fetch!(payment, :creditor_iban))}</IBAN></Id></CdtrAcct>
    <RmtInf><Ustrd>#{xml(payment[:remittance] || "")}</Ustrd></RmtInf>
    </CdtTrfTxInf>
    </PmtInf>
    </CstmrCdtTrfInitn>
    </Document>
    """
  end

  @doc "Returns the short pain.001 version or the default for the payment type."
  @spec short_version(String.t() | nil, boolean()) :: String.t()
  def short_version(nil, true), do: @instant_version
  def short_version(nil, false), do: @normal_version

  def short_version(value, _instant) when is_binary(value) do
    value
    |> String.split(":")
    |> List.last()
  end

  # The DK data formats use 1999-01-01 as "no execution date"; banks such as
  # DKB reject instant transfers (HKIPZ) carrying a real date (code 9150).
  defp default_date(true), do: ~D[1999-01-01]
  defp default_date(_instant), do: Date.utc_today()

  defp agent(_tag, nil), do: ""
  defp agent(_tag, ""), do: ""

  defp agent(tag, bic) do
    "<#{tag}><FinInstnId><BIC>#{xml(bic)}</BIC></FinInstnId></#{tag}>"
  end

  defp amount_string(value) do
    value
    |> to_string()
    |> String.replace(",", ".")
    |> then(fn value ->
      case String.split(value, ".", parts: 2) do
        [whole, fraction] -> whole <> "." <> String.pad_trailing(fraction, 2, "0")
        [whole] -> whole <> ".00"
      end
    end)
  end

  defp message_id do
    "FINTS-" <>
      (DateTime.utc_now() |> Calendar.strftime("%Y%m%d%H%M%S")) <>
      "-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
  end

  defp xml(nil), do: ""

  defp xml(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end
end
