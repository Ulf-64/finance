defmodule FinTS.Quirks do
  @moduledoc """
  The one place for bank-specific data and workarounds.

  FinTS is mostly self-describing: versions, TAN methods and formats come from
  the BPD/UPD (`FinTS.Params`), so a new bank usually needs no code. When a
  bank still deviates from the specification or needs data the protocol does
  not deliver, the workaround belongs here instead of in the dialog or a
  business transaction module. Name the bank and the observed behaviour (with
  the response code, if any) next to each entry.

  Protocol tolerances that apply to every bank, such as accepting several
  segment versions, stay with the segment definitions and `FinTS.Params`.
  """

  # Banks whose BIC the library knows. The protocol does not deliver it, but
  # `KTI1` account references need it; callers pass `:bics` for other banks.
  @bics %{
    # comdirect
    "20041111" => "COBADEHDXXX",
    # DKB
    "12030000" => "BYLADEM1001"
  }

  @doc """
  Returns the BIC for `bank_code`: from the caller's `bics` map first, then from
  the built-in table, otherwise `nil`.
  """
  @spec bic(String.t() | nil, map() | nil) :: String.t() | nil
  def bic(bank_code, bics \\ nil) do
    (bics && Map.get(bics, bank_code)) || Map.get(@bics, bank_code)
  end

  @doc """
  Removes control characters from a bank response text (`HIRMG`/`HIRMS`,
  already converted to UTF-8) so it can be displayed.
  """
  @spec clean_text(term()) :: term()
  def clean_text(text) when is_binary(text) do
    text
    # DKB puts a 0x13 control character where a dash belongs.
    |> String.replace("\x13", "-")
    # Other control characters are replaced so they cannot garble the UI.
    |> String.replace(~r/[\x00-\x1F\x7F]/, " ")
  end

  def clean_text(text), do: text
end
