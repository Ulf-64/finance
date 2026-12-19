defmodule Finance.Notifier.TelegramTest do
  @moduledoc """
  Only the unconfigured path is sent through here — the configured one would
  make a real request to api.telegram.org, which has no place in a test suite.
  Which credentials apply is checked via `credentials/0` instead.
  """
  # Not async: these tests mutate globally configured application env.
  use Finance.DataCase, async: false

  alias Finance.Notifications
  alias Finance.Notifications.TelegramChannel
  alias Finance.Notifier.Telegram

  @env [bot_token: "111:env-token", chat_id: "111"]
  @saved %{"enabled" => "true", "bot_token" => "222:saved-token", "chat_id" => "222"}

  describe "credentials/0" do
    setup do
      Application.put_env(:finance, :telegram, @env)
      on_exit(fn -> Application.delete_env(:finance, :telegram) end)
    end

    test "falls back to the environment while nothing is saved" do
      assert Telegram.credentials() == {:ok, "111:env-token", "111"}
    end

    test "prefers the saved channel over the environment" do
      {:ok, _} = Notifications.update_telegram_channel(%TelegramChannel{}, @saved)

      assert Telegram.credentials() == {:ok, "222:saved-token", "222"}
    end

    test "a disabled channel silences Telegram even with the environment set" do
      {:ok, _} =
        Notifications.update_telegram_channel(%TelegramChannel{}, %{@saved | "enabled" => "false"})

      assert Telegram.credentials() == :error
      assert Telegram.send_test("egal") == {:error, :not_configured}
    end
  end

  describe "TelegramChannel.changeset/2" do
    test "requires token and chat id only while enabled" do
      refute TelegramChannel.changeset(%TelegramChannel{}, %{"enabled" => "true"}).valid?
      assert TelegramChannel.changeset(%TelegramChannel{}, %{"enabled" => "false"}).valid?
    end

    test "a blank token keeps the stored one" do
      {:ok, channel} = Notifications.update_telegram_channel(%TelegramChannel{}, @saved)

      {:ok, channel} =
        Notifications.update_telegram_channel(channel, %{"bot_token" => "", "chat_id" => " 333 "})

      assert channel.bot_token == "222:saved-token"
      assert channel.chat_id == "333"
    end

    test "rejects malformed token and chat id" do
      changeset =
        TelegramChannel.changeset(%TelegramChannel{}, %{"bot_token" => "abc", "chat_id" => "x y"})

      assert %{bot_token: [_], chat_id: [_]} = errors_on(changeset)
    end

    test "accepts group ids and channel names" do
      for chat_id <- ["-1001234567890", "@finance_alerts"] do
        changeset =
          TelegramChannel.changeset(%TelegramChannel{}, %{@saved | "chat_id" => chat_id})

        assert changeset.valid?, "should accept #{chat_id}"
      end
    end
  end

  describe "send_message/1 without credentials" do
    test "stays dormant instead of failing" do
      Application.put_env(:finance, :telegram, [])
      on_exit(fn -> Application.delete_env(:finance, :telegram) end)

      assert Telegram.send_message("egal") == :ok
    end

    test "treats a blank token or chat id as unconfigured" do
      # Unset env vars surface as nil; a half-filled .env surfaces as "".
      for config <- [
            [bot_token: nil, chat_id: "123"],
            [bot_token: "", chat_id: "123"],
            [bot_token: "  ", chat_id: "123"],
            [bot_token: "abc", chat_id: nil],
            [bot_token: "abc", chat_id: ""]
          ] do
        Application.put_env(:finance, :telegram, config)
        assert Telegram.send_message("egal") == :ok, "should no-op for #{inspect(config)}"
      end

      on_exit(fn -> Application.delete_env(:finance, :telegram) end)
    end
  end

  describe "Finance.Notifier.notify/1" do
    test "swallows a raising implementation" do
      Application.put_env(:finance, :notifier, __MODULE__.Boom)
      on_exit(fn -> Application.put_env(:finance, :notifier, Finance.NotifierStub) end)

      assert Finance.Notifier.notify("egal") == :ok
    end
  end

  defmodule Boom do
    @moduledoc false
    @behaviour Finance.Notifier

    @impl true
    def send_message(_text), do: raise("boom")
  end
end
