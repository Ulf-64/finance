defmodule Finance.Banking.ConsentWorker do
  @moduledoc """
  Warns before a PSD2 consent expires, so the user can re-authorize in time.

  Does nothing while PSD2 is disabled (`Finance.Banking.psd2_enabled?/0`).

  Reminders are throttled per connection: once every three days while the
  consent is within the seven-day warning window. A successful re-auth resets
  the marker (see `Finance.Banking.persist_session/4`).
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  alias Finance.Banking.BankConnection
  alias Finance.Notifier
  alias Finance.Repo

  @warning_days 7
  @reminder_interval_hours 72

  @impl Oban.Worker
  def perform(_job) do
    if Finance.Banking.psd2_enabled?() do
      send_reminders()
    else
      :ok
    end
  end

  defp send_reminders do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    cutoff = DateTime.add(now, @warning_days, :day)
    reminder_cutoff = DateTime.add(now, -@reminder_interval_hours, :hour)

    BankConnection
    |> where(
      [c],
      c.status == "active" and c.provider != "fints" and
        not is_nil(c.consent_valid_until)
    )
    |> where([c], c.consent_valid_until <= ^cutoff)
    |> where(
      [c],
      is_nil(c.last_consent_reminder_at) or c.last_consent_reminder_at <= ^reminder_cutoff
    )
    |> Repo.all()
    |> Enum.each(fn connection ->
      Notifier.notify(message(connection, now))

      connection
      |> BankConnection.sync_changeset(%{last_consent_reminder_at: now})
      |> Repo.update()
    end)

    :ok
  end

  defp message(connection, now) do
    date = Calendar.strftime(connection.consent_valid_until, "%d.%m.%Y")

    if DateTime.compare(connection.consent_valid_until, now) == :lt do
      "Die Einwilligung für #{connection.aspsp_name} ist am #{date} abgelaufen. " <>
        "Bitte verbinde die Bank erneut."
    else
      "Die Einwilligung für #{connection.aspsp_name} läuft am #{date} ab. " <>
        "Bitte verbinde die Bank rechtzeitig erneut."
    end
  end
end
