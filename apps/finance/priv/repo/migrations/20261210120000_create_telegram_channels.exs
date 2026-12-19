defmodule Finance.Repo.Migrations.CreateTelegramChannels do
  use Ecto.Migration

  @moduledoc """
  The Telegram channel as set up on the settings page. A single row for the
  whole installation (see `Finance.Notifications.TelegramChannel`); while it
  is missing, the TELEGRAM_* environment variables still apply.
  """

  def change do
    create table(:telegram_channels) do
      add :enabled, :boolean, null: false, default: true
      add :bot_token, :string
      add :chat_id, :string

      timestamps()
    end
  end
end
