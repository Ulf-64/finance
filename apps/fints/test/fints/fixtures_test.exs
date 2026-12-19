defmodule FinTS.FixturesTest do
  @moduledoc """
  Checks the anonymized AqHBCI recordings from the production host.

  The fixtures are length-preserving anonymized copies of real comdirect and
  DKB dialogs. They must stay parseable byte for byte and must not contain
  account numbers, names or amounts from the original logs.
  """

  use ExUnit.Case, async: true

  alias FinTS.{Envelope, Segments, Wire}

  @fixtures Path.wildcard(Path.join(__DIR__, "../fixtures/*.fints"))

  test "every fixture round-trips byte for byte" do
    for path <- @fixtures do
      message = File.read!(path)

      assert {:ok, decoded} = Wire.decode(message), path
      assert Wire.encode(decoded) == message, path
    end
  end

  test "every message header carries its own byte length" do
    for path <- @fixtures do
      message = File.read!(path)

      assert {:ok, [header | _segments]} = Wire.decode(message), path
      assert [["HNHBK", "1", "3"], size | _fields] = header, path
      assert String.to_integer(size) == byte_size(message), path
    end
  end

  test "every encrypted body decodes as a FinTS message" do
    for path <- @fixtures do
      message = File.read!(path)
      {:ok, segments} = Wire.decode(message)

      for segment <- segments, segment_type(segment) == "HNVSD" do
        assert [_header, {:binary, inner}] = segment, path
        assert {:ok, inner_segments} = Wire.decode(inner), path
        assert inner_segments != []
      end
    end
  end

  test "the comdirect BPD contains the expected parameter versions" do
    message = File.read!(fixture("comdirect_anonymous_bpd_response.fints"))

    assert {:ok, decoded} = Envelope.decode(message)
    assert decoded.dialog_id != ""
    assert decoded.message_number == 1

    versions =
      Map.new(decoded.segments, fn segment ->
        header = hd(segment)
        {Enum.at(header, 0), Enum.at(header, 2)}
      end)

    assert versions["HIBPA"] == "3"
    assert versions["HICAZS"] == "1"
    assert versions["HISPAS"] == "1"
    assert versions["HIIPZS"] == "1"
    assert versions["HITANS"] == "6"
    assert versions["HIPINS"] == "1"
    assert versions["HIVPPS"] == "1"
  end

  test "the login request uses the two-step PIN/TAN security profile" do
    message = File.read!(fixture("comdirect_login_request.fints"))
    {:ok, segments} = Wire.decode(message)

    hnvsk = Enum.find(segments, &(segment_type(&1) == "HNVSK"))
    assert {:ok, hnvsk} = Segments.decode(hnvsk)
    assert hnvsk.fields.security_profile.security_method == "PIN"
    assert hnvsk.fields.security_profile.security_method_version == 2
    assert hnvsk.fields.security_function == "998"

    inner = inner_segments(message)

    hnshk = Enum.find(inner, &(segment_type(&1) == "HNSHK"))
    assert {:ok, hnshk} = Segments.decode(hnshk)
    assert hnshk.fields.security_profile.security_method == "PIN"
    assert hnshk.fields.security_profile.security_method_version == 2
    assert hnshk.fields.security_function == "901"

    hnsha = Enum.find(inner, &(segment_type(&1) == "HNSHA"))
    assert {:ok, hnsha} = Segments.decode(hnsha)
    assert hnsha.fields.user_defined_signature.pin == "******"
  end

  test "the login response carries the decoupled TAN challenge" do
    message = File.read!(fixture("comdirect_login_response.fints"))

    assert {:ok, decoded} = Envelope.decode(message)
    types = Enum.map(decoded.segments, &segment_type/1)

    assert "HITAN" in types
    assert "HIUPD" in types

    h_it = Enum.find(decoded.segments, &(segment_type(&1) == "HITAN"))
    assert [["HITAN", _number, "6" | _reference] | _fields] = h_it
  end

  test "the saldo, camt and transfer fixtures keep their response codes" do
    assert "HISAL" in inner_types("comdirect_saldo_response.fints")

    camt_error = inner_message("comdirect_camz_error_response.fints")
    assert response_code?(camt_error, "3010")

    transfer = inner_message("comdirect_transfer_9076_response.fints")
    assert response_code?(transfer, "9076")

    vop = inner_message("comdirect_vop_response.fints")
    assert "HIVPP" in Enum.map(vop, &segment_type/1)
  end

  test "the DKB fixture keeps the unregistered product error" do
    segments = inner_message("dkb_9078_response.fints")
    assert response_code?(segments, "9078")
  end

  test "fixtures contain no real IBANs" do
    country_prefix =
      ~r/^(DE|AT|CH|NL|FR|BE|LU|DK|SE|NO|FI|PL|CZ|SK|HU|IT|ES|PT|IE|GB)\d{2}[A-Z0-9]{10,30}$/

    for value <- all_text_values() do
      refute Regex.match?(country_prefix, value), "possible IBAN left in fixture: #{value}"
    end
  end

  test "XML payloads contain no plain-text values" do
    for data <- all_binary_values() do
      if String.starts_with?(data, "<?xml") do
        for text_node <- xml_text_nodes(data) do
          refute Regex.match?(~r/[a-z]/, text_node),
                 "possible plain text left in XML: #{String.slice(text_node, 0, 40)}"
        end
      end
    end
  end

  defp fixture(name), do: Path.join(__DIR__, "../fixtures/#{name}")

  defp inner_message(path) do
    message = File.read!(fixture(path))
    {:ok, segments} = Wire.decode(message)

    case Enum.find(segments, &(segment_type(&1) == "HNVSD")) do
      nil -> segments
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp inner_segments(message) do
    {:ok, segments} = Wire.decode(message)

    case Enum.find(segments, &(segment_type(&1) == "HNVSD")) do
      nil -> segments
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp inner_types(path) do
    path |> inner_message() |> Enum.map(&segment_type/1)
  end

  defp response_code?(segments, code) do
    Enum.any?(segments, fn segment ->
      segment_type(segment) in ["HIRMG", "HIRMS"] and
        Enum.any?(text_values(segment), &String.starts_with?(&1, code))
    end)
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil

  defp all_text_values do
    for path <- @fixtures,
        segment <- all_segments(File.read!(path)),
        value <- text_values(segment) do
      value
    end
  end

  defp all_binary_values do
    for path <- @fixtures,
        segment <- all_segments(File.read!(path)),
        element <- segment,
        {:binary, data} <- List.wrap(element) do
      data
    end
  end

  defp all_segments(message) do
    {:ok, segments} = Wire.decode(message)

    Enum.flat_map(segments, fn segment ->
      inner =
        if segment_type(segment) == "HNVSD" do
          case segment do
            [_header, {:binary, data}] -> all_segments(data)
            _other -> []
          end
        else
          []
        end

      [segment | inner]
    end)
  end

  defp text_values(segment) do
    for element <- segment, value <- List.wrap(element), is_binary(value), do: value
  end

  defp xml_text_nodes(data) do
    data
    |> String.split(~r/(<[^>]*>)/, include_captures: true, trim: true)
    |> Enum.reject(&String.starts_with?(&1, "<"))
  end
end
