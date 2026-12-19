defmodule Finance.Banking.BankDirectory do
  @moduledoc """
  Minimal bank-code directory for the account setup wizard.

  The app does not bundle a full German BLZ file. This list only resolves the
  banks that have a dedicated connection here (plus the DKB POC bank); other
  bank codes still work, the wizard then asks for the bank name. Whether PSD2
  is available is decided by Enable Banking's ASPSP list, not by this module.
  """

  @banks [
    %{name: "Comdirect", blz: "20041133"},
    %{name: "Deutsche Kreditbank (DKB)", blz: "12030000"},
    %{name: "Hanseatic Bank", blz: "20120700"},
    %{name: "Trade Republic", blz: nil}
  ]

  @doc "Known banks for the identifier lookup and the service list."
  def all, do: @banks

  @doc "Resolves an 8-digit bank code, or `nil` when the code is not bundled."
  def find_by_blz(blz) when is_binary(blz) do
    Enum.find(@banks, &(&1.blz == blz))
  end

  def find_by_blz(_blz), do: nil

  @doc """
  Normalizes a bank name for fuzzy comparison (case, umlauts, punctuation).
  """
  def normalize_name(name) when is_binary(name) do
    name
    |> String.downcase()
    |> String.replace("ä", "ae")
    |> String.replace("ö", "oe")
    |> String.replace("ü", "ue")
    |> String.replace("ß", "ss")
    |> String.replace(~r/[^a-z0-9]+/, "")
  end

  def normalize_name(_name), do: ""
end
