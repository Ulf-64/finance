defmodule FinanceWeb.DatabaseLive do
  use FinanceWeb, :live_view

  alias Finance.Database

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:backup_dir, Database.backup_dir())
     |> assign(:backups, Database.list_backups())
     |> assign(:encryption, encryption_state())
     |> assign(:check_result, nil)
     |> assign(:schema_version, Database.schema_version())
     |> assign(:password_form, password_form())}
  end

  @impl true
  def handle_event("backup", _params, socket) do
    case Database.backup(:manual) do
      {:ok, path} ->
        {:noreply,
         socket
         |> put_flash(:info, "Sicherung erstellt: #{Path.basename(path)}")
         |> assign(:backups, Database.list_backups())}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Sicherung fehlgeschlagen: #{reason}")}
    end
  end

  def handle_event("check", %{"kind" => kind}, socket) do
    kind = if kind == "quick", do: :quick, else: :full
    label = if kind == :quick, do: "Schnellprüfung", else: "Vollständige Prüfung"

    result =
      case Database.integrity_check(kind) do
        :ok ->
          %{tone: :ok, title: "#{label}: ok", message: "Die Datenbank ist konsistent."}

        {:error, reason} ->
          %{
            tone: :error,
            title: "#{label}: Fehler gefunden",
            message: to_string(reason)
          }
      end

    {:noreply, assign(socket, :check_result, result)}
  end

  def handle_event("repair", _params, socket) do
    case Database.repair() do
      :ok ->
        {:noreply,
         put_flash(
           socket,
           :info,
           "Datenbank neu aufgebaut (REINDEX und VACUUM abgeschlossen)."
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Reparatur fehlgeschlagen: #{reason}")}
    end
  end

  def handle_event("change_password", %{"database_password" => params}, socket) do
    case Database.change_password(
           params["current_password"],
           params["new_password"],
           params["password_confirmation"]
         ) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Datenbankpasswort geändert. Neue Sicherungen verwenden das neue Passwort; " <>
             "ältere Sicherungen bleiben mit dem bisherigen Passwort verschlüsselt."
         )
         |> assign(:password_form, password_form())
         |> assign(:encryption, encryption_state())}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, reason)}
    end
  end

  defp encryption_state do
    %{enabled: Database.encrypted?(), cipher: Database.cipher_available?()}
  end

  defp password_form do
    to_form(
      %{
        "current_password" => "",
        "new_password" => "",
        "password_confirmation" => ""
      },
      as: :database_password
    )
  end

  defp format_size(bytes) when bytes >= 1_048_576,
    do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  defp format_size(bytes) when bytes >= 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{bytes} B"

  defp format_time(%DateTime{} = time), do: Calendar.strftime(time, "%d.%m.%Y %H:%M:%S UTC")

  defp backup_kind(:automatic), do: "automatisch"
  defp backup_kind(:manual), do: "manuell"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Datenbank & Sicherung
        <:subtitle>Backups, Integritätsprüfung, Reparatur und Verschlüsselung</:subtitle>
      </.header>

      <p class="mb-6 text-sm text-base-content/70">
        Die Datenbank enthält die Daten aller Benutzer dieser Instanz.
        Alle Aktionen laufen direkt auf der SQLite-Datei.
      </p>

      <section class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <div class="mb-3 flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 class="text-sm font-medium">Sicherung</h2>
            <p class="text-xs text-base-content/60">
              Ablage: <code class="text-xs break-all">{@backup_dir}</code>
            </p>
          </div>
          <button
            type="button"
            phx-click="backup"
            phx-disable-with="Sicherung läuft…"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Backup jetzt erstellen
          </button>
        </div>

        <p :if={@backups == []} class="text-sm text-base-content/70">
          Noch keine Sicherungen vorhanden. Automatische Sicherungen laufen täglich um 03:00 Uhr UTC.
        </p>

        <ul :if={@backups != []} class="divide-y divide-base-200">
          <li
            :for={backup <- @backups}
            class="flex flex-wrap items-center justify-between gap-2 py-2"
          >
            <div class="min-w-0">
              <p class="truncate text-sm font-medium">{backup.name}</p>
              <p class="text-xs text-base-content/60">
                {backup_kind(backup.kind)} · {format_size(backup.size)} · {format_time(
                  backup.updated_at
                )}
              </p>
            </div>
            <.link
              href={~p"/einstellungen/datenbank/backups/#{backup.name}"}
              class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
            >
              Herunterladen
            </.link>
          </li>
        </ul>

        <p class="mt-3 text-xs text-base-content/60">
          Automatische Sicherungen werden auf die neuesten {Database.backup_keep()} Stück begrenzt;
          manuelle Sicherungen bleiben erhalten.
        </p>
      </section>

      <section class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="text-sm font-medium">Integrität</h2>
        <p class="mb-3 text-xs text-base-content/60">
          <code>PRAGMA quick_check</code>
          prüft die Struktur, <code>PRAGMA integrity_check</code>
          zusätzlich alle Inhalte. Die vollständige Prüfung kann bei großen Datenbanken dauern.
        </p>

        <div class="flex flex-wrap gap-2">
          <button
            type="button"
            phx-click="check"
            phx-value-kind="quick"
            phx-disable-with="Prüfung läuft…"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Schnellprüfung
          </button>
          <button
            type="button"
            phx-click="check"
            phx-value-kind="full"
            phx-disable-with="Prüfung läuft…"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Vollständige Prüfung
          </button>
        </div>

        <div
          :if={@check_result}
          class={[
            "mt-3 rounded-lg border p-3",
            @check_result.tone == :ok && "border-success/40 bg-success/10",
            @check_result.tone == :error && "border-error/40 bg-error/10"
          ]}
        >
          <p class="text-sm font-medium">{@check_result.title}</p>
          <pre class="mt-1 whitespace-pre-wrap break-words text-xs">{@check_result.message}</pre>
        </div>
      </section>

      <section class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="text-sm font-medium">Reparatur</h2>
        <p class="mb-3 text-xs text-base-content/60">
          Baut Indizes neu auf (<code>REINDEX</code>) und schreibt die Datei neu (<code>VACUUM</code>).
          Das behebt Fragmentierung und Inkonsistenzen, ersetzt aber keine Sicherung bei
          beschädigten Seiten.
        </p>
        <button
          type="button"
          phx-click="repair"
          phx-disable-with="Reparatur läuft…"
          data-confirm="Datenbank jetzt neu aufbauen? Das kann bei großen Datenbanken einige Zeit dauern."
          class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
        >
          Datenbank neu aufbauen
        </button>
      </section>

      <section class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="text-sm font-medium">Verschlüsselung</h2>

        <p :if={@encryption.enabled && @encryption.cipher} class="mt-2 text-sm">
          <span class="rounded-md bg-[var(--positive-soft)] px-1.5 py-0.5 text-[11px] font-medium text-[var(--positive)]">
            aktiv
          </span>
          <span class="ml-2">Die Datenbank ist mit SQLCipher verschlüsselt.</span>
        </p>

        <div :if={@encryption.enabled && @encryption.cipher} class="mt-4 max-w-md">
          <p class="mb-3 text-xs text-base-content/60">
            Das aktuelle Passwort ist der Inhalt der Schlüsseldatei
            (<code>DATABASE_KEY_FILE</code>).
          </p>

          <.form
            for={@password_form}
            id="database-password-form"
            phx-submit="change_password"
            class="space-y-3"
          >
            <.input
              field={@password_form[:current_password]}
              type="password"
              label="Aktuelles Passwort"
              autocomplete="current-password"
              required
            />
            <.input
              field={@password_form[:new_password]}
              type="password"
              label="Neues Passwort"
              autocomplete="new-password"
              required
            />
            <.input
              field={@password_form[:password_confirmation]}
              type="password"
              label="Neues Passwort bestätigen"
              autocomplete="new-password"
              required
            />
            <button
              type="submit"
              phx-disable-with="Passwort wird geändert…"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Passwort ändern
            </button>
          </.form>

          <p class="mt-3 text-xs text-base-content/60">
            Bereits erstellte Sicherungen behalten das Passwort, mit dem sie erstellt wurden.
            Für die Wiederherstellung wird das jeweilige alte Passwort benötigt.
          </p>
        </div>

        <div :if={not @encryption.enabled} class="mt-2 text-sm">
          <span class="rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] text-muted">
            nicht aktiv
          </span>
          <p class="mt-2 text-base-content/70">
            Die Datenbank ist unverschlüsselt. Aktiviere die Verschlüsselung über <code>DATABASE_KEY_FILE</code>; beim nächsten Start wird die bestehende Datenbank
            konvertiert. Das Passwort kann danach hier geändert werden.
          </p>
        </div>

        <p :if={@encryption.enabled && not @encryption.cipher} class="mt-2 text-sm text-error">
          Diese exqlite-Installation wurde ohne SQLCipher gebaut. Das gesetzte
          <code>DATABASE_KEY_FILE</code> kann nicht verwendet werden.
        </p>
      </section>

      <section class="rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="text-sm font-medium">Schema</h2>
        <p class="mt-1 text-sm text-base-content/70">
          Aktuelle Version: <span class="font-mono">{@schema_version || "–"}</span>
        </p>
        <p class="mt-1 text-xs text-base-content/60">
          Schema-Upgrades laufen beim Start über <code>Finance.Release.migrate()</code>: auf einer temporären Kopie, mit
          Integritätsprüfung und der bisherigen Datei als <code>.pre-upgrade-*</code>-Sicherung.
        </p>
      </section>

      <div class="mt-6">
        <.link navigate={~p"/einstellungen"} class="link text-sm">
          ← Zurück zu den Einstellungen
        </.link>
      </div>
    </Layouts.app>
    """
  end
end
