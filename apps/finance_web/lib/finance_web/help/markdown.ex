defmodule FinanceWeb.Help.Markdown do
  @moduledoc """
  Renders the Markdown subset used by the help pages to HTML.

  All text is escaped and only a few tags are allowed, so a help text cannot
  inject markup. Anything else (raw HTML, tables, images, external links)
  raises, which fails the build of `FinanceWeb.Help`.
  """

  @allowed_tags ~w(h1 h2 h3 p ul ol li strong em code a)

  @doc """
  Converts Markdown to an HTML string. `source` names the file in errors.
  """
  @spec to_html!(String.t(), String.t()) :: String.t()
  def to_html!(markdown, source) do
    {:ok, ast, _messages} = EarmarkParser.as_ast(markdown)
    ast |> Enum.map(&render(&1, source)) |> IO.iodata_to_binary()
  end

  defp render(text, _source) when is_binary(text), do: escape(text)

  defp render({tag, attrs, children, _meta}, source) when tag in @allowed_tags do
    inner = Enum.map(children, &render(&1, source))
    ["<", tag, render_attrs(tag, attrs, source), ">", inner, "</", tag, ">"]
  end

  defp render(node, source) do
    raise ArgumentError, "unsupported Markdown in #{source}: #{inspect(node)}"
  end

  # Only internal links, rendered like `<.link navigate>` so they stay in the
  # LiveView session.
  defp render_attrs("a", [{"href", "/" <> _ = href}], _source) do
    [~s( href="), escape(href), ~s(" data-phx-link="redirect" data-phx-link-state="push")]
  end

  defp render_attrs(_tag, [], _source), do: []

  # The parser marks inline code with class="inline"; drop it.
  defp render_attrs("code", [{"class", "inline"}], _source), do: []

  defp render_attrs(tag, attrs, source) do
    raise ArgumentError, "unsupported attributes on <#{tag}> in #{source}: #{inspect(attrs)}"
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
