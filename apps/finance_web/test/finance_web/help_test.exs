defmodule FinanceWeb.HelpTest do
  use ExUnit.Case, async: true

  alias FinanceWeb.Help
  alias FinanceWeb.Help.Markdown

  describe "Markdown.to_html!/2" do
    test "renders the allowed subset" do
      html =
        Markdown.to_html!(
          "# Titel\n\nText mit **fett**, *kursiv* und `code`.\n\n- eins\n- zwei\n",
          "t.md"
        )

      assert html =~ "<h1>Titel</h1>"
      assert html =~ "<strong>fett</strong>"
      assert html =~ "<em>kursiv</em>"
      assert html =~ "<code>code</code>"
      assert html =~ "<ul><li>eins</li><li>zwei</li></ul>"
    end

    test "escapes text" do
      assert Markdown.to_html!("a & b < c", "t.md") =~ "a &amp; b &lt; c"
    end

    test "renders internal links as LiveView navigation" do
      html = Markdown.to_html!("[Regeln](/rules)", "t.md")

      assert html =~
               ~s(<a href="/rules" data-phx-link="redirect" data-phx-link-state="push">Regeln</a>)
    end

    test "rejects raw HTML, external links and images" do
      for markdown <- [
            "<script>alert(1)</script>",
            "[x](https://example.com)",
            "[x](javascript:alert(1))",
            "![bild](/b.png)"
          ] do
        assert_raise ArgumentError, ~r/unsupported/, fn -> Markdown.to_html!(markdown, "t.md") end
      end
    end
  end

  describe "page/1" do
    test "has help for the main pages" do
      assert {:safe, html} = Help.page(FinanceWeb.DashboardLive)
      assert html =~ "<h1>"
      assert {:safe, _} = Help.page(FinanceWeb.SettingsLive)
    end

    test "returns nil for pages without help" do
      assert Help.page(FinanceWeb.SessionLockLive) == nil
      assert Help.page(nil) == nil
    end
  end
end
