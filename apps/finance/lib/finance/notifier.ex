defmodule Finance.Notifier do
  @moduledoc """
  Behaviour for pushing a short notification to the user's phone.

  Swapped via `config :finance, :notifier, ...` — `Notifier.Multi` in dev/prod
  (Telegram plus macOS Notification Center), a stub in tests (no network, no
  real bot token).

  Delivery is best-effort by design: a notification that can't be sent must
  never fail the work that produced it, so callers ignore the return value and
  the implementation logs its own failures.
  """

  @callback send_message(text :: String.t()) :: :ok | {:error, term()}

  @doc "Returns the configured notifier module."
  def impl, do: Application.get_env(:finance, :notifier, Finance.Notifier.Telegram)

  @doc """
  Sends `text`, swallowing every failure. Returns `:ok` unconditionally so a
  dead network or a misconfigured bot can't roll back a caller's transaction.
  """
  @spec notify(String.t()) :: :ok
  def notify(text) when is_binary(text) do
    impl().send_message(text)
    :ok
  rescue
    error ->
      require Logger
      Logger.warning("Notifier raised: #{inspect(error)}")
      :ok
  end
end
