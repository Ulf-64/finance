defmodule Finance.Exports.Xml do
  @moduledoc "Minimal XML helpers shared by the XML-based exporters."

  @doc """
  Escapes `value` for use in XML text or attributes and drops control
  characters that are not allowed in XML 1.0. `nil` becomes `""`.
  """
  @spec escape(String.t() | nil) :: String.t()
  def escape(nil), do: ""

  def escape(value) when is_binary(value) do
    value
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F]/u, "")
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  @doc "Renders `<tag>escaped value</tag>`, or nothing when `value` is nil or blank."
  @spec el(String.t(), String.t() | nil) :: iodata()
  def el(_tag, nil), do: []
  def el(_tag, ""), do: []
  def el(tag, value), do: ["<", tag, ">", escape(value), "</", tag, ">"]
end
