defmodule Finance.Notifier.Telegram do
  @moduledoc """
  Sends notifications through the Telegram Bot API (`sendMessage`).

  Bot token and chat id come from the settings page
  (`Finance.Notifications.TelegramChannel`). As long as nothing was saved
  there, two values from the environment apply, read via
  `config :finance, :telegram` in `runtime.exs`:

    * `TELEGRAM_BOT_TOKEN` — from @BotFather after creating the bot
    * `TELEGRAM_CHAT_ID` — the chat to post into. Send your bot any message,
      then read the id from
      `https://api.telegram.org/bot<TOKEN>/getUpdates`.

  Without both configured this module is a no-op that logs once per call at
  debug level, so the feature stays dormant instead of erroring until the
  token is set.

  Messages use `parse_mode: "HTML"` — of Telegram's two formatting modes it's
  the forgiving one. MarkdownV2 requires escaping over a dozen characters, and
  German payee strings are full of them (`.`, `-`, `(`).
  """

  @behaviour Finance.Notifier

  require Logger

  alias Finance.Notifications.TelegramChannel
  alias Finance.Repo

  @api_base "https://api.telegram.org"

  @impl Finance.Notifier
  def send_message(text) when is_binary(text) do
    case credentials() do
      {:ok, token, chat_id} -> post(token, chat_id, text)
      :error -> Logger.debug("Telegram not configured — skipping notification")
    end
  end

  @doc """
  Like `send_message/1`, but reports a missing setup as
  `{:error, :not_configured}` instead of staying quiet, so the settings page
  can tell the user what went wrong.
  """
  @spec send_test(String.t()) :: :ok | {:error, term()}
  def send_test(text) when is_binary(text) do
    case credentials() do
      {:ok, token, chat_id} -> post(token, chat_id, text)
      :error -> {:error, :not_configured}
    end
  end

  @doc """
  The credentials in effect: the saved channel if there is one (a disabled
  channel means no delivery, even with the environment set), otherwise the
  environment.
  """
  @spec credentials() :: {:ok, String.t(), String.t()} | :error
  def credentials do
    case Repo.one(TelegramChannel) do
      nil -> env_credentials()
      %TelegramChannel{enabled: true} = channel -> check(channel.bot_token, channel.chat_id)
      %TelegramChannel{} -> :error
    end
  end

  @doc "Whether `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` are both set."
  @spec env_configured?() :: boolean()
  def env_configured?, do: env_credentials() != :error

  defp post(token, chat_id, text) do
    url = "#{@api_base}/bot#{token}/sendMessage"

    body = %{
      chat_id: chat_id,
      text: text,
      parse_mode: "HTML",
      # Amounts and dates need no preview, and a link preview would push the
      # actual message off screen in the notification.
      disable_web_page_preview: true
    }

    case Req.post(url, json: body, receive_timeout: 10_000, retry: :transient) do
      {:ok, %Req.Response{status: 200}} ->
        :ok

      {:ok, %Req.Response{status: status, body: response_body}} ->
        # The token is in the URL, never in the log.
        Logger.warning("Telegram sendMessage failed (#{status}): #{inspect(response_body)}")
        {:error, {:http_status, status}}

      {:error, reason} ->
        Logger.warning("Telegram sendMessage unreachable: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp env_credentials do
    config = Application.get_env(:finance, :telegram, [])
    check(config[:bot_token], config[:chat_id])
  end

  defp check(token, chat_id) do
    if present?(token) and present?(chat_id) do
      {:ok, token, chat_id}
    else
      :error
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
