defmodule FinTS.VoP do
  @moduledoc """
  Verification of Payee (VoP) helpers.

  `HKVPP` starts the name check together with the payment order. The bank
  answers with `HIVPP` (VoP id, validity and a pain.002 status report) and
  `HIRMS`; `HKVPA` executes the payment with the VoP id. A mismatch is
  reported as a `"vop"` challenge for the UI.
  """

  @type details :: %{
          vop_id: binary() | nil,
          valid_until: map() | nil,
          polling_id: binary() | nil,
          report_descriptor: String.t() | nil,
          report: map() | nil,
          single: map() | nil,
          notice: String.t() | nil,
          result: String.t() | nil,
          name: String.t() | nil,
          iban: String.t() | nil,
          text: String.t() | nil
        }

  @mismatch_codes ["RVNM", "RVNA"]

  @doc "Parses the `HIVPP v1` segment and the pain.002 report of a response."
  @spec parse([FinTS.segment()]) :: details() | nil
  def parse(segments) do
    case Enum.find(segments, &(segment_type(&1) == "HIVPP")) do
      nil ->
        nil

      segment ->
        case FinTS.Segments.decode_raw(segment) do
          {:ok, %{elements: elements}} -> parse_elements(elements, segments)
          _error -> nil
        end
    end
  end

  defp parse_elements(elements, segments) do
    vop_id = binary(Enum.at(elements, 0))
    valid_until = valid_until(Enum.at(elements, 1))
    polling_id = binary(Enum.at(elements, 2))
    descriptor = text(Enum.at(elements, 3))
    report = parse_report(Enum.at(elements, 4))
    single = parse_single(Enum.at(elements, 5))
    notice = text(Enum.at(elements, 6))

    result =
      (single && single.result) ||
        (report && report.result) ||
        (notice && result_from_notice(notice)) ||
        if(code?(segments, "0025"), do: "RVMC")

    %{
      vop_id: vop_id,
      valid_until: valid_until,
      polling_id: polling_id,
      report_descriptor: descriptor,
      report: report,
      single: single,
      notice: notice,
      result: result,
      name: (single && single.name) || (report && report.name),
      iban: (single && single.iban) || (report && report.iban),
      text: (single && single.text) || (report && report.text) || notice
    }
  end

  @doc "Whether the response asks for a name check (`9076`)."
  @spec required?([FinTS.segment()]) :: boolean()
  def required?(segments) do
    Enum.any?(responses(segments), &(&1.code == "9076"))
  end

  @doc "Whether the VoP result is a name deviation."
  @spec mismatch?(details() | nil) :: boolean()
  def mismatch?(nil), do: false

  def mismatch?(%{result: result}) when is_binary(result) do
    result in @mismatch_codes or
      (String.contains?(result, "Abweichung") and not String.contains?(result, "Keine"))
  end

  def mismatch?(_details), do: false

  @doc "Builds the `vop` challenge map for the LiveView."
  @spec challenge(details()) :: map()
  def challenge(details) do
    %{
      "type" => "vop",
      "name" => details.name,
      "iban" => details.iban,
      "text" => details.text,
      "vop_id" => details.vop_id,
      "result" => details.result
    }
  end

  @doc "Returns the HIRMS/HIRMG responses of a message."
  @spec responses([FinTS.segment()]) :: [map()]
  def responses(segments) do
    for segment <- segments,
        segment_type(segment) in ["HIRMG", "HIRMS"],
        {:ok, %{elements: elements}} <- [FinTS.Segments.decode_raw(segment)],
        element <- elements,
        response <- [parse_response(element)],
        response != nil do
      response
    end
  end

  @doc "Whether the responses contain `code`."
  @spec code?([FinTS.segment()], String.t()) :: boolean()
  def code?(segments, code), do: Enum.any?(responses(segments), &(&1.code == code))

  ## pain.002

  defp parse_report(nil), do: nil

  defp parse_report({:binary, data}) when is_binary(data) and data != "",
    do: parse_report_xml(data)

  defp parse_report(_element), do: nil

  defp parse_report_xml(data) do
    # Entities are refused explicitly (XXE, entity expansion).
    with {document, _rest} <-
           :xmerl_scan.string(String.to_charlist(data),
             quiet: true,
             encoding: :latin1,
             allow_entities: false
           ) do
      reference = find_first(document, "OrgnlTxRef")
      transaction = find_first(document, "TxInfAndSts")

      name =
        text_at(reference, ["Cdtr", "Nm"]) ||
          text_at(reference, ["Cdtr", "Pty", "Nm"]) ||
          text_at(reference, ["Dbtr", "Nm"]) ||
          text_at(reference, ["Dbtr", "Pty", "Nm"])

      iban =
        text_at(reference, ["CdtrAcct", "Id", "IBAN"]) ||
          text_at(reference, ["DbtrAcct", "Id", "IBAN"])

      result =
        text_at(transaction, ["TxSts"]) ||
          text_at(transaction, ["Sts", "Cd"]) ||
          text_at(transaction, ["StsRsnInf", "Rsn", "Cd"]) ||
          text_at(document, ["TxSts"])

      text =
        document
        |> all_text("AddtlInf")
        |> Enum.join("\n")
        |> empty_to_nil()

      %{name: name, iban: iban, result: result, text: text}
    else
      _error -> nil
    end
  rescue
    _error -> nil
  catch
    _kind, _reason -> nil
  end

  defp parse_single(nil), do: nil
  defp parse_single(""), do: nil

  defp parse_single(element) do
    case values(element) do
      [iban, info_iban, name, other_id, result, reason | _rest] ->
        %{
          iban: text(iban),
          info_iban: text(info_iban),
          name: text(name),
          other_id: text(other_id),
          result: text(result),
          reason: text(reason),
          text: text(reason)
        }

      _other ->
        nil
    end
  end

  ## Responses

  defp parse_response(element) do
    case values(element) do
      [code | rest] when is_binary(code) and code != "" ->
        %{
          code: code,
          reference: utf8(Enum.at(rest, 0)),
          text: utf8(Enum.at(rest, 1)),
          parameters: rest |> Enum.drop(2) |> Enum.map(&utf8/1)
        }

      _other ->
        nil
    end
  end

  defp result_from_notice(text) do
    cond do
      String.contains?(text, "Keine Namensabweichung") -> "RVMC"
      String.contains?(text, "Namensabweichung") -> "RVNM"
      true -> nil
    end
  end

  ## Helpers

  defp valid_until(element) when is_list(element) do
    case values(element) do
      [date, time | _] -> %{date: text(date), time: text(time)}
      [date] -> %{date: text(date), time: nil}
      _other -> nil
    end
  end

  defp valid_until(_element), do: nil

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil

  defp values(element) when is_binary(element), do: [element]
  defp values(element) when is_list(element), do: element
  defp values(_element), do: []

  defp binary({:binary, data}) when is_binary(data) and data != "", do: data
  defp binary(_element), do: nil

  defp text(element) when is_binary(element) and element != "", do: utf8(element)
  defp text(_element), do: nil

  # FinTS text is ISO-8859-1. Keep already valid UTF-8 untouched so fixtures
  # and newer banks do not get double-encoded.
  defp utf8(value) when is_binary(value) do
    if String.valid?(value) do
      value
    else
      :unicode.characters_to_binary(value, :latin1, :utf8)
    end
  end

  defp utf8(value) when is_list(value), do: Enum.map(value, &utf8/1)
  defp utf8(value), do: value

  defp empty_to_nil(nil), do: nil
  defp empty_to_nil(""), do: nil
  defp empty_to_nil(value), do: value

  ## XML helpers

  defp text_at(node, path) do
    node
    |> child_path(path)
    |> node_text()
  end

  defp child_path(node, []), do: node
  defp child_path(nil, _path), do: nil

  defp child_path(node, [name | rest]) do
    node
    |> children(name)
    |> List.first()
    |> child_path(rest)
  end

  defp all_text(node, name) do
    node
    |> all_elements()
    |> Enum.filter(&(name(&1) == name))
    |> Enum.map(&node_text/1)
    |> Enum.reject(&is_nil/1)
  end

  defp find_first(node, name) do
    Enum.find(all_elements(node), &(name(&1) == name))
  end

  defp all_elements({:xmlElement, _, _, _, _, _, _, _, content, _, _, _} = element) do
    [element | Enum.flat_map(content, &all_elements/1)]
  end

  defp all_elements(_node), do: []

  defp children(node, name) do
    node
    |> element_children()
    |> Enum.filter(&(name(&1) == name))
  end

  defp element_children({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    Enum.filter(content, &match?({:xmlElement, _, _, _, _, _, _, _, _, _, _, _}, &1))
  end

  defp element_children(_node), do: []

  defp node_text(nil), do: nil

  defp node_text({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    content
    |> Enum.flat_map(&text_content/1)
    |> List.to_string()
    |> String.trim()
    |> empty_to_nil()
  end

  defp node_text(_node), do: nil

  defp text_content({:xmlText, _, _, _, value, _}), do: [value]
  defp text_content(_node), do: []

  defp name({:xmlElement, name, _, _, _, _, _, _, _, _, _, _}) do
    name |> Atom.to_string() |> String.split(":") |> List.last()
  end

  defp name(_node), do: nil
end
