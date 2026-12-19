defmodule Finance.Notifications.TelegramChannel do
  @moduledoc """
  The Telegram delivery channel, set up on the settings page.

  One row for the whole installation, not one per user: every alert goes
  through `Finance.Notifier`, which knows no user (contract price alerts and
  consent reminders have none). While no row exists,
  `Finance.Notifier.Telegram` falls back to `TELEGRAM_BOT_TOKEN` and
  `TELEGRAM_CHAT_ID` from the environment.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "telegram_channels" do
    field :enabled, :boolean, default: true
    field :bot_token, :string, redact: true
    field :chat_id, :string

    timestamps()
  end

  # "123456789:AA…" as handed out by @BotFather.
  @token_format ~r/^\d+:[A-Za-z0-9_-]+$/
  # A numeric chat id (negative for groups) or a public "@channelname".
  @chat_id_format ~r/^(-?\d+|@\w{5,})$/

  @doc """
  A blank `bot_token` keeps the stored one: the form never sends the token
  back to the browser, so an empty field means "unchanged".
  """
  def changeset(channel, attrs) do
    channel
    |> cast(attrs, [:enabled, :bot_token, :chat_id])
    |> keep_stored_token()
    |> update_change(:bot_token, &String.trim/1)
    |> update_change(:chat_id, &String.trim/1)
    |> validate_format(:bot_token, @token_format, message: "sieht nicht wie ein Bot-Token aus")
    |> validate_format(:chat_id, @chat_id_format,
      message: "muss eine Zahl oder ein @Kanalname sein"
    )
    |> validate_required_when_enabled()
  end

  defp keep_stored_token(changeset) do
    case fetch_change(changeset, :bot_token) do
      {:ok, nil} -> delete_change(changeset, :bot_token)
      _ -> changeset
    end
  end

  defp validate_required_when_enabled(changeset) do
    if get_field(changeset, :enabled) do
      validate_required(changeset, [:bot_token, :chat_id])
    else
      changeset
    end
  end
end
