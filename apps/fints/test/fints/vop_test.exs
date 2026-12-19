defmodule FinTS.VoPTest do
  use ExUnit.Case, async: true

  alias FinTS.{VoP, Wire}

  @vop Path.join(__DIR__, "../fixtures/comdirect_vop_response.fints")
  @mismatch Path.join(__DIR__, "../fixtures/comdirect_transfer_9076_response.fints")

  test "parses the VoP response and its pain.002 report" do
    segments = inner_segments(File.read!(@vop))
    details = VoP.parse(segments)

    assert is_binary(details.vop_id)
    assert details.valid_until.date == "20261121"
    assert details.valid_until.time == "024110"
    assert details.report_descriptor == "sepade.pain.002.001.10.xsd"
    assert details.report != nil
    assert is_binary(details.report.result) or details.report.result == nil

    assert VoP.code?(segments, "0025")
    refute VoP.mismatch?(details)
  end

  test "recognizes the 9076 name check" do
    segments = inner_segments(File.read!(@mismatch))
    assert VoP.required?(segments)
    assert VoP.code?(segments, "9076")
  end

  test "converts Latin-1 response text to UTF-8" do
    text = :unicode.characters_to_binary("VOP-Ausführungsauftrag nicht nötig.", :utf8, :latin1)
    segments = [[["HIRMS", "3", "2"], ["3091", "", text]]]

    assert [response] = VoP.responses(segments)
    assert response.text == "VOP-Ausführungsauftrag nicht nötig."
    assert String.valid?(response.text)
    assert Jason.encode!(%{responses: [response]})
  end

  test "builds a vop challenge" do
    challenge =
      VoP.challenge(%{
        name: "Max Mustermann",
        iban: "DE02120300000000202051",
        text: "Der Name weicht ab.",
        vop_id: <<1, 2, 3>>,
        result: "RVNM"
      })

    assert challenge["type"] == "vop"
    assert challenge["name"] == "Max Mustermann"
    assert challenge["result"] == "RVNM"
    assert challenge["vop_id"] == <<1, 2, 3>>
  end

  defp inner_segments(message) do
    {:ok, segments} = Wire.decode(message)

    case Enum.find(segments, fn segment -> segment_type(segment) == "HNVSD" end) do
      nil -> segments
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
