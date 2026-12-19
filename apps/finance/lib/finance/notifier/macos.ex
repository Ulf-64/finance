defmodule Finance.Notifier.MacOS do
  @moduledoc """
  Shows alerts in macOS Notification Center via `osascript`.

  Only useful for the local bundle (`make osx_app`): the notification appears
  on the machine the server runs on, and `osascript` exists only there. In a
  Linux container or on CI this module is a no-op, so it can stay in the
  default fan-out (`Finance.Notifier.Multi`).

  Notifications are attributed to *Script Editor*, not Finance: `osascript` is
  the sending process. macOS asks for permission the first time one is shown
  (System Settings → Notifications → Script Editor); until then AppleScript
  drops them silently.

  The alerts are written in Telegram's HTML parse mode (`<b>`, see
  `Finance.Notifications.Alert`). A notification would show those tags
  literally, so they are flattened to plain text here.
  """

  @behaviour Finance.Notifier

  require Logger

  @impl Finance.Notifier
  def send_message(text) when is_binary(text) do
    if available?() do
      run(script(text))
    else
      Logger.debug("osascript not available — skipping notification")
    end
  end

  @doc false
  # Public so the test can check stripping and escaping without actually
  # popping a notification.
  @spec script(String.t()) :: String.t()
  def script(text) do
    body =
      text
      |> String.replace(~r/<[^>]*>/, "")
      |> String.replace("&lt;", "<")
      |> String.replace("&gt;", ">")
      # Last, so an escaped `&amp;lt;` does not turn into a tag again.
      |> String.replace("&amp;", "&")
      |> String.split(~r/\s+/, trim: true)
      |> Enum.join(" ")

    ~s(display notification "#{escape(body)}" with title "Finance")
  end

  defp run(script) do
    case System.cmd("osascript", ["-e", script], stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      # AppleScript refuses with a short reason ("execution error: …"), which
      # is all we can report; a failed notification must never fail the caller.
      {output, status} ->
        Logger.warning("macOS notification failed (#{status}): #{String.trim(output)}")
        {:error, {:exit_status, status}}
    end
  end

  defp available? do
    :os.type() == {:unix, :darwin} and System.find_executable("osascript") != nil
  end

  # AppleScript string literals know only two escapes: `\\` and `\"`. Line
  # breaks are already collapsed by `script/1`. The argument is passed as its
  # own argv element, so no shell quoting applies.
  defp escape(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
  end
end
