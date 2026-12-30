defmodule FinanceWeb.NotificationLive do
  use FinanceWeb, :live_view

  alias Finance.Notifications

  @impl true
  def mount(_params, _session, socket) do
    {:ok, load_settings(socket)}
  end

  @impl true
  def handle_event("validate", %{"notification_setting" => attrs}, socket) do
    changeset =
      socket.assigns.settings
      |> Notifications.change_settings(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"notification_setting" => attrs}, socket) do
    case Notifications.update_settings(socket.assigns.settings, attrs) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> put_flash(:info, "Benachrichtigungen gespeichert.")
         |> load_settings()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("test", _params, socket) do
    Notifications.send_test_message()

    {:noreply,
     put_flash(
       socket,
       :info,
       "Testnachricht abgeschickt. Kommt nichts an, prüfe Telegram unter Einstellungen › Benachrichtigungen."
     )}
  end

  def handle_event("reset", _params, socket) do
    count = Notifications.reset_history(socket.assigns.current_scope)

    {:noreply,
     socket
     |> put_flash(:info, "#{count} Einträge gelöscht. Der nächste Import meldet wieder alles.")
     |> load_settings()}
  end

  defp load_settings(socket) do
    scope = socket.assigns.current_scope
    settings = Notifications.get_settings(scope)

    socket
    |> assign(:settings, settings)
    |> assign(:form, to_form(Notifications.change_settings(settings)))
    |> assign(:sent_count, Notifications.sent_count(scope))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Benachrichtigungen
        <:subtitle>Was Finance dir per Telegram meldet</:subtitle>
      </.header>

      <p class="mb-6 text-sm text-base-content/70">
        Geprüft wird nach jedem Import — dann, wenn sich die Daten tatsächlich ändern.
        Jede Meldung geht genau einmal raus.
      </p>

      <.form
        for={@form}
        id="notification-settings-form"
        phx-change="validate"
        phx-submit="save"
        class="space-y-6"
      >
        <section class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-3 text-sm font-medium">Meldungen</h2>

          <.input
            field={@form[:budget_alerts]}
            type="checkbox"
            label="Budget überschritten"
          />
          <.input
            field={@form[:anomaly_alerts]}
            type="checkbox"
            label="Anomalien (Kategorie oder einzelne Buchung)"
          />
          <.input
            field={@form[:subscription_alerts]}
            type="checkbox"
            label="Neues Abo, Preisänderung oder neuer regelmäßiger Eingang"
          />
          <.input
            field={@form[:liquidity_alerts]}
            type="checkbox"
            label="Liquidität fällt unter die Reserve"
          />
          <.input
            field={@form[:contract_deadline_alerts]}
            type="checkbox"
            label="Kündigungsfrist eines Vertrags naht"
          />
        </section>

        <section class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-1 text-sm font-medium">Kündigungsfristen</h2>
          <p class="mb-3 text-xs text-base-content/60">
            Täglich geprüft: Erinnerung, sobald die Frist eines
            <.link navigate={~p"/contracts"} class="underline hover:text-base-content">
              Vertrags
            </.link>
            in diesem Zeitraum endet.
          </p>

          <.input
            field={@form[:contract_reminder_days]}
            type="number"
            min="1"
            label="Tage vorher erinnern"
          />
        </section>

        <section class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-1 text-sm font-medium">Reserve</h2>
          <p class="mb-3 text-xs text-base-content/60">
            Warnung, sobald der vorhergesagte Tiefpunkt darunter fällt. 0 € heißt „nicht ins Minus".
            Dieselbe Schwelle zeichnet die
            <.link navigate={~p"/liquiditaet"} class="underline hover:text-base-content">
              Liquiditätsvorschau
            </.link>
            als Linie ein.
          </p>

          <.input
            field={@form[:liquidity_threshold]}
            type="number"
            step="0.01"
            label="Schwelle in Euro"
          />
        </section>

        <button
          type="submit"
          id="save-notification-settings"
          class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
        >
          Speichern
        </button>
      </.form>

      <section class="mt-8 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-1 text-sm font-medium">Zustellung prüfen</h2>
        <p class="mb-3 text-xs text-base-content/60">
          Bot-Token und Chat-ID richtest du unter
          <.link navigate={~p"/einstellungen/benachrichtigungen"} class="link">
            Einstellungen › Benachrichtigungen
          </.link>
          ein.
        </p>
        <button
          type="button"
          id="send-test-notification"
          phx-click="test"
          class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium hover:bg-base-200"
        >
          Testnachricht senden
        </button>
      </section>

      <section class="mt-4 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-1 text-sm font-medium">Verlauf</h2>
        <p class="mb-3 text-xs text-base-content/60">
          {@sent_count} Meldungen wurden bereits verschickt und werden nicht wiederholt.
          Zurücksetzen meldet beim nächsten Import erneut alles, was gerade zutrifft.
        </p>
        <button
          type="button"
          id="reset-notification-history"
          phx-click="reset"
          data-confirm="Verlauf wirklich zurücksetzen?"
          class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium hover:bg-base-200"
        >
          Verlauf zurücksetzen
        </button>
      </section>
    </Layouts.app>
    """
  end
end
