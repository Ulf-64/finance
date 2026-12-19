defmodule Finance.Notifier.Multi do
  @moduledoc """
  Forwards every alert to several notifiers (`config :finance, :notifiers`).

  The default is Telegram plus Notification Center (`Finance.Notifier.MacOS`).
  Telegram still covers the phone and the Docker deployment; the macOS one is
  a no-op outside the bundle.

  Each implementation is called on its own and its failure is swallowed — one
  dead channel must not silence the other, same reasoning as
  `Finance.Notifier.notify/1`.
  """

  @behaviour Finance.Notifier

  require Logger

  @impl Finance.Notifier
  def send_message(text) when is_binary(text) do
    Enum.each(notifiers(), &deliver(&1, text))
    :ok
  end

  defp notifiers do
    Application.get_env(:finance, :notifiers, [Finance.Notifier.Telegram])
  end

  defp deliver(impl, text) do
    impl.send_message(text)
  rescue
    error -> Logger.warning("#{inspect(impl)} raised: #{inspect(error)}")
  end
end
