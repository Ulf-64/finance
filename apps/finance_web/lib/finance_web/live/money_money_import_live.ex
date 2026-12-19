defmodule FinanceWeb.MoneyMoneyImportLive do
  use FinanceWeb, :live_view

  alias Finance.MoneyMoney.DatabaseImport

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(result: nil, error: nil, importing: false)
      |> allow_upload(:database,
        accept: ~w(.sqlite .sqlite3 .db),
        max_entries: 1,
        max_file_size: 200_000_000
      )

    {:ok, socket}
  end

  @impl true
  def handle_event("validate", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("cancel-upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :database, ref)}
  end

  def handle_event("import", params, socket) do
    password = Map.get(params, "password", "")
    user_id = socket.assigns.current_scope.user.id
    live_view = self()

    results =
      consume_uploaded_entries(socket, :database, fn %{path: path}, entry ->
        copy_upload(path, entry)
      end)

    case results do
      [{_name, path}] when is_binary(path) ->
        case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
               try do
                 result = DatabaseImport.import(path, user_id: user_id, password: password)
                 send(live_view, {:money_money_import_result, result})
               after
                 File.rm(path)
               end
             end) do
          {:ok, pid} ->
            Process.monitor(pid)
            {:noreply, assign(socket, importing: true, result: nil, error: nil)}

          {:error, reason} ->
            File.rm(path)

            {:noreply,
             assign(socket,
               importing: false,
               error: "Import konnte nicht gestartet werden: #{inspect(reason)}"
             )}
        end

      [{_name, {:error, message}}] ->
        {:noreply, assign(socket, importing: false, error: message)}

      [] ->
        {:noreply, assign(socket, error: "Bitte eine MoneyMoney-Datenbank auswählen.")}
    end
  end

  @impl true
  def handle_info({:money_money_import_result, {:ok, summary}}, socket) do
    {:noreply, assign(socket, importing: false, result: summary, error: nil)}
  end

  def handle_info({:money_money_import_result, {:error, reason}}, socket) do
    {:noreply, assign(socket, importing: false, result: nil, error: error_message(reason))}
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # database details and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    if socket.assigns.importing do
      {:noreply,
       assign(socket,
         importing: false,
         error: "Der Import wurde unerwartet abgebrochen. Bitte erneut versuchen."
       )}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        MoneyMoney-Datenbank importieren
        <:subtitle>
          Konten, Kategorien, Regeln, Umsätze, Splits, Depots und Empfänger aus
          einer MoneyMoney-SQLite-Datei übernehmen.
        </:subtitle>
      </.header>

      <div class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4 text-sm">
        <p class="font-medium">Was wird importiert?</p>
        <p class="mt-1 text-base-content/70">
          Konten und Kontogruppen, Kategorien und Regeln, Umsätze inklusive
          Splitbuchungen, Depots und Wertpapiere sowie Empfänger. Salden kommen
          aus der MoneyMoney-Saldo-Kurve; liegt dort kein Saldo vor, wird der
          Anfangssaldo plus Umsätze verwendet.
        </p>
        <p class="mt-2 text-base-content/70">
          Nicht importiert werden Budgets, Kontoauszug-PDFs, Zahlungen/Vorlagen
          sowie PINs und Bankzugangsdaten. Diese Objekte liegen in MoneyMoney
          in BLOBs oder sind bewusst nicht Teil der App.
        </p>
      </div>

      <form
        id="money-money-import-form"
        phx-change="validate"
        phx-submit="import"
        class="space-y-4"
      >
        <label
          for={@uploads.database.ref}
          phx-drop-target={@uploads.database.ref}
          class="block cursor-pointer rounded-lg border-2 border-dashed border-base-300 bg-base-100 p-8 text-center transition hover:border-base-content/30 hover:bg-base-200/50"
        >
          <.icon name="hero-circle-stack" class="mx-auto size-8 text-base-content/40" />
          <p class="mt-2 text-sm font-medium">MoneyMoney-Datenbank auswählen</p>
          <p class="mt-1 text-xs text-base-content/60">
            Kopie der Datei <span class="font-mono">MoneyMoney.sqlite</span>
            (oder <span class="font-mono">MoneyMoney-Backup.sqlite</span>) hier ablegen.
            Maximal 200 MB. Die Datei wird nur lesend geöffnet.
          </p>
          <.live_file_input upload={@uploads.database} class="sr-only" />
        </label>

        <div :for={entry <- @uploads.database.entries} class="rounded-lg border border-base-300 p-3">
          <div class="flex items-center justify-between gap-3">
            <div class="flex-1 min-w-0">
              <div class="truncate text-sm font-medium">{entry.client_name}</div>
              <div class="text-xs text-base-content/60">
                {format_size(entry.client_size)} · {entry.progress}%
              </div>
            </div>
            <button
              type="button"
              phx-click="cancel-upload"
              phx-value-ref={entry.ref}
              aria-label="Entfernen"
              class="text-base-content/50 hover:text-error"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>
          <div :for={err <- upload_errors(@uploads.database, entry)} class="mt-2 text-sm text-error">
            {upload_error_to_string(err)}
          </div>
        </div>

        <div :for={err <- upload_errors(@uploads.database)} class="text-sm text-error">
          {upload_error_to_string(err)}
        </div>

        <div>
          <label for="money-money-password" class="text-xs text-base-content/70">
            MoneyMoney-Datenbankpasswort
            <span class="text-base-content/40">— nur bei verschlüsselter Datenbank</span>
          </label>
          <input
            id="money-money-password"
            type="password"
            name="password"
            autocomplete="off"
            class="mt-1 block w-full max-w-md rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />
          <p class="mt-1 text-xs text-base-content/50">
            Das Passwort wird nur für diesen Import verwendet und nicht gespeichert.
          </p>
        </div>

        <button
          type="submit"
          phx-disable-with="Import läuft …"
          disabled={@importing or @uploads.database.entries == []}
          class="rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-content disabled:cursor-not-allowed disabled:opacity-50"
        >
          Import starten
        </button>
      </form>

      <div
        :if={@importing}
        class="mt-6 flex items-center gap-3 rounded-lg border border-base-300 bg-base-100 p-4 text-sm"
      >
        <span class="loading loading-spinner loading-sm"></span>
        <span>
          Die MoneyMoney-Datenbank wird importiert. Das kann bei großen Datenbanken etwas dauern.
        </span>
      </div>

      <div
        :if={@error}
        class="mt-6 rounded-lg border border-error/30 bg-error/10 p-4 text-sm text-error"
      >
        {@error}
      </div>

      <div :if={@result} class="mt-8 space-y-4">
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="flex items-baseline gap-3">
            <div class="text-2xl font-semibold">{@result.transactions}</div>
            <div class="text-sm text-base-content/70">Umsätze importiert</div>
          </div>
          <div class="mt-1 text-xs text-base-content/60">
            MoneyMoney-Schema-Version {@result.schema_version}
            <span :if={@result.split_parts > 0}>· {@result.split_parts} Split-Teile</span>
            <span :if={@result.skipped_transactions > 0}>
              · {@result.skipped_transactions} bereits vorhanden oder ohne Konto
            </span>
          </div>
        </div>

        <div class="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <.count_card label="Konten" value={@result.accounts} />
          <.count_card label="Depots" value={@result.depots} />
          <.count_card label="Kategorien" value={@result.categories} />
          <.count_card label="Regeln" value={@result.rules} />
          <.count_card label="Kontogruppen" value={@result.account_groups} />
          <.count_card label="Kategoriegruppen" value={@result.category_groups} />
          <.count_card label="Positionen" value={@result.holdings} />
          <.count_card label="Empfänger" value={@result.recipients} />
        </div>

        <div :if={@result.warnings != []} class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="mb-2 text-sm font-medium">Hinweise</div>
          <ul class="space-y-1 text-sm text-base-content/70">
            <li :for={warning <- @result.warnings} class="flex gap-2">
              <.icon name="hero-information-circle-mini" class="mt-0.5 size-4 shrink-0" />
              <span>{warning}</span>
            </li>
          </ul>
        </div>

        <div :if={@result.errors != []} class="rounded-lg border border-error/30 bg-error/5 p-4">
          <div class="mb-2 text-sm font-medium text-error">Nicht übernommene Datensätze</div>
          <ul class="space-y-1 text-sm">
            <li :for={{context, message} <- @result.errors} class="text-base-content/70">
              <span class="font-medium">{context}:</span> {message}
            </li>
          </ul>
        </div>

        <div class="flex flex-wrap gap-3">
          <.link navigate={~p"/transactions"} class="text-sm font-medium text-primary hover:underline">
            Umsätze ansehen &rarr;
          </.link>
          <.link navigate={~p"/accounts"} class="text-sm font-medium text-primary hover:underline">
            Konten ansehen &rarr;
          </.link>
        </div>
      </div>

      <p class="mt-8 text-sm text-base-content/60">
        Andere Dateiformate?
        <.link navigate={~p"/transactions/import"} class="font-medium text-primary hover:underline">
          Zum Datei-Import
        </.link>
      </p>
    </Layouts.app>
    """
  end

  defp count_card(assigns) do
    ~H"""
    <div class="rounded-lg border border-base-300 bg-base-100 p-3">
      <div class="text-xl font-semibold">{@value}</div>
      <div class="text-xs text-base-content/60">{@label}</div>
    </div>
    """
  end

  defp upload_copy_path do
    Path.join(System.tmp_dir!(), "moneymoney-import-#{System.unique_integer([:positive])}.sqlite")
  end

  defp copy_upload(source, entry) do
    destination = upload_copy_path()

    result =
      case File.rename(source, destination) do
        :ok -> :ok
        {:error, _reason} -> File.cp(source, destination)
      end

    case result do
      :ok ->
        File.chmod(destination, 0o600)
        {:ok, {entry.client_name, destination}}

      {:error, reason} ->
        {:ok,
         {entry.client_name,
          {:error, "Upload konnte nicht übernommen werden: #{:file.format_error(reason)}"}}}
    end
  end

  defp error_message(:password_required) do
    "Die Datenbank ist verschlüsselt. Bitte das MoneyMoney-Datenbankpasswort eingeben."
  end

  defp error_message(:cipher_unavailable) do
    "Dieser Build unterstützt SQLCipher nicht. Die App muss mit SQLCIPHER=1 gebaut werden, um eine verschlüsselte MoneyMoney-Datenbank zu lesen."
  end

  defp error_message(:invalid_password_or_database) do
    "Das Passwort ist falsch oder die Datei ist keine MoneyMoney-Datenbank."
  end

  defp error_message(:not_found) do
    "Die Datei wurde nicht gefunden."
  end

  defp error_message({:missing_tables, tables}) do
    "Das ist keine MoneyMoney-Datenbank. Fehlende Tabellen: #{Enum.join(tables, ", ")}."
  end

  defp error_message(reason) when is_binary(reason), do: reason
  defp error_message(reason), do: inspect(reason)

  defp upload_error_to_string(:too_large), do: "Datei ist zu groß (max. 200 MB)"
  defp upload_error_to_string(:not_accepted), do: "Nur .sqlite, .sqlite3 oder .db sind erlaubt"
  defp upload_error_to_string(:too_many_files), do: "Nur eine Datei auf einmal"
  defp upload_error_to_string(err), do: to_string(err)

  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{Float.round(bytes / 1024 / 1024, 1)} MB"
end
