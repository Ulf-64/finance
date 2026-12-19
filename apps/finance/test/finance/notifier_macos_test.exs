defmodule Finance.Notifier.MacOSTest do
  @moduledoc """
  Only the AppleScript source is checked here. Sending one would pop a real
  notification (and need Notification Center permission) inside the test run.
  """
  use ExUnit.Case, async: true

  alias Finance.Notifier.MacOS

  describe "script/1" do
    test "strips Telegram HTML and collapses the alert's line breaks" do
      script =
        MacOS.script("""
        ⚠️ <b>Lebensmittel</b> über Budget

        412,00 von 400,00 · 103 %
        """)

      assert script ==
               ~s(display notification "⚠️ Lebensmittel über Budget 412,00 von 400,00 · 103 %" with title "Finance")
    end

    test "decodes entities so user text is not shown escaped" do
      # `Alert` escapes counterparty names for Telegram's HTML parse mode.
      assert MacOS.script("AT&amp;T &lt;Kabel&gt;") ==
               ~s(display notification "AT&T <Kabel>" with title "Finance")
    end

    test "escapes quotes and backslashes for the AppleScript literal" do
      assert MacOS.script(~s(Er sagte "Nein")) ==
               ~s(display notification "Er sagte \\"Nein\\"" with title "Finance")

      assert MacOS.script(~s(C:\\Temp)) ==
               ~s(display notification "C:\\\\Temp" with title "Finance")
    end
  end
end
