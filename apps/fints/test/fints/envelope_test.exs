defmodule FinTS.EnvelopeTest do
  use ExUnit.Case, async: true

  alias FinTS.{Envelope, Segments, Wire}

  @now ~N[2026-11-20 12:34:56]

  @security %{
    bank: %{country: "280", bank_code: "20041111"},
    user_id: "9999999999",
    system_id: "0",
    security_reference: "1234567",
    now: @now
  }

  describe "encode/1" do
    test "wraps an anonymous message and sets the final size" do
      envelope = %Envelope{security: @security, segments: [hkidn()]}

      assert {:ok, binary} = Envelope.encode(envelope)

      assert {:ok, segments} = Wire.decode(binary)
      assert Enum.map(segments, &segment_type/1) == ["HNHBK", "HNVSK", "HNVSD", "HNHBS"]

      assert [["HNHBK", "1", "3"], size, "300", "0", "1"] = hd(segments)
      assert size == String.pad_leading(Integer.to_string(byte_size(binary)), 12, "0")

      assert [["HNVSD", "999", "1"], {:binary, inner}] = Enum.at(segments, 2)
      assert {:ok, inner_segments} = Wire.decode(inner)
      assert Enum.map(inner_segments, &segment_type/1) == ["HKIDN"]
      assert [["HKIDN", "2", "2"] | _fields] = hd(inner_segments)

      assert [["HNHBS", "3", "1"], "1"] = List.last(segments)

      assert {:ok, decoded} = Envelope.decode(binary)
      assert decoded.dialog_id == "0"
      assert decoded.message_number == 1
      assert Enum.map(decoded.segments, &segment_type/1) == ["HKIDN"]
    end

    test "signs an authenticated message and puts PIN and TAN into HNSHA" do
      security = Map.merge(@security, %{pin: "12345", tan: "987654"})
      envelope = %Envelope{security: security, segments: [hkidn()]}

      assert {:ok, binary} = Envelope.encode(envelope)
      assert {:ok, segments} = Wire.decode(binary)

      assert [["HNHBK", "1", "3"], size, "300", "0", "1"] = hd(segments)
      assert size == String.pad_leading(Integer.to_string(byte_size(binary)), 12, "0")

      assert [["HNVSD", "999", "1"], {:binary, inner}] = Enum.at(segments, 2)
      assert {:ok, inner_segments} = Wire.decode(inner)
      assert Enum.map(inner_segments, &segment_type/1) == ["HNSHK", "HKIDN", "HNSHA"]
      assert [["HNSHK", "2", "4"] | _fields] = hd(inner_segments)
      assert [["HKIDN", "3", "2"] | _fields] = Enum.at(inner_segments, 1)

      assert [["HNSHA", "4", "2"], "1234567", "", ["12345", "987654"]] =
               Enum.at(inner_segments, 2)

      assert [["HNHBS", "5", "1"], "1"] = List.last(segments)

      assert {:ok, decoded} = Envelope.decode(binary)
      assert Enum.map(decoded.segments, &segment_type/1) == ["HKIDN"]
    end

    test "wraps an anonymous message without security headers" do
      envelope = %Envelope{security: nil, segments: [hkidn()]}

      assert {:ok, binary} = Envelope.encode(envelope)
      assert {:ok, segments} = Wire.decode(binary)
      assert Enum.map(segments, &segment_type/1) == ["HNHBK", "HKIDN", "HNHBS"]

      assert [["HNHBK", "1", "3"], size, "300", "0", "1"] = hd(segments)
      assert size == String.pad_leading(Integer.to_string(byte_size(binary)), 12, "0")
      assert [["HNHBS", "3", "1"], "1"] = List.last(segments)

      assert {:ok, decoded} = Envelope.decode(binary)
      assert decoded.dialog_id == "0"
      assert Enum.map(decoded.segments, &segment_type/1) == ["HKIDN"]
    end

    test "renumbers body segments and keeps the message number" do
      envelope = %Envelope{message_number: 7, security: @security, segments: [hkidn(9)]}

      assert {:ok, binary} = Envelope.encode(envelope)
      assert {:ok, segments} = Wire.decode(binary)
      assert [["HNHBK", "1", "3"], _size, "300", "0", "7"] = hd(segments)
      assert [["HNHBS", "3", "1"], "7"] = List.last(segments)
    end
  end

  describe "decode/1" do
    test "reads a recorded message and strips the security segments" do
      message = File.read!(Path.join(__DIR__, "../fixtures/dialog_init.fints"))

      assert {:ok, decoded} = Envelope.decode(message)
      assert decoded.dialog_id == "430711670077=043999659571CN9D="
      assert decoded.message_number == 2
      assert decoded.reference == {"430711670077=043999659571CN9D=", 2}
      assert Enum.map(decoded.segments, &segment_type/1) == ["HIRMG"]
    end
  end

  defp hkidn(number \\ 1) do
    {:ok, segment} =
      Segments.encode(%{
        type: "HKIDN",
        number: number,
        version: 2,
        fields: %{
          bank_identifier: %{country_identifier: "280", bank_code: "20041111"},
          customer_id: "9999999999",
          system_id: "0",
          system_id_status: "0"
        }
      })

    segment
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
