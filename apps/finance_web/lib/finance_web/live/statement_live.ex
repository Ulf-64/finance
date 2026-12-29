defmodule FinanceWeb.StatementLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Statements

  @impl true
  def mount(_params, _session, socket) do
    accounts = Accounts.list_accounts(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(:accounts, accounts)
     |> assign(:upload_account_id, default_account_id(accounts))
     |> assign(:upload_date, Date.utc_today())
     |> assign(:filter_account_id, nil)
     |> assign(:filter_unvisited, false)
     |> assign(:editing, nil)
     |> assign(:editing_value, "")
     |> assign(:preview_id, nil)
     |> assign(:upload_errors, [])
     |> assign(:unvisited, 0)
     |> assign(:groups, [])
     |> load_statements()
     |> allow_upload(:pdf,
       accept: ~w(.pdf application/pdf),
       max_entries: 10,
       max_file_size: 20_000_000
     )}
  end

  defp default_account_id([%{id: id}]), do: id
  defp default_account_id(_), do: nil

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply,
     socket
     |> assign(:upload_account_id, parse_account_id(params["account_id"]))
     |> assign(:upload_date, parse_date(params["statement_date"]) || socket.assigns.upload_date)}
  end

  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(:filter_account_id, parse_account_id(params["account_id"]))
     |> assign(:filter_unvisited, params["unvisited"] == "true")
     |> load_statements()}
  end

  def handle_event("cancel-upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :pdf, ref)}
  end

  def handle_event("upload", _params, socket) do
    scope = socket.assigns.current_scope

    results =
      consume_uploaded_entries(socket, :pdf, fn %{path: path}, entry ->
        data = File.read!(path)

        result =
          Statements.create(
            scope,
            %{
              account_id: socket.assigns.upload_account_id,
              statement_date: socket.assigns.upload_date
            },
            %{
              filename: entry.client_name,
              content_type: entry.client_type,
              data: data
            }
          )

        {:ok, {entry.client_name, result}}
      end)

    {imported, skipped, errors} =
      Enum.reduce(results, {0, 0, []}, fn
        {_name, {:ok, _statement}}, {imported, skipped, errors} ->
          {imported + 1, skipped, errors}

        {name, {:error, :duplicate}}, {imported, skipped, errors} ->
          {imported, skipped + 1, [{name, "bereits vorhanden"} | errors]}

        {name, {:error, %Ecto.Changeset{} = changeset}}, {imported, skipped, errors} ->
          {imported, skipped + 1, [{name, changeset_error(changeset)} | errors]}

        {name, {:error, :not_a_pdf}}, {imported, skipped, errors} ->
          {imported, skipped + 1, [{name, "keine PDF-Datei"} | errors]}

        {name, {:error, reason}}, {imported, skipped, errors} ->
          {imported, skipped + 1, [{name, Statements.error_message(reason)} | errors]}
      end)

    socket =
      socket
      |> load_statements()
      |> assign(:upload_errors, Enum.reverse(errors))
      |> put_flash(:info, summary(imported, skipped))

    {:noreply, socket}
  end

  def handle_event("preview", %{"id" => id}, socket) do
    id = String.to_integer(id)
    preview = if socket.assigns.preview_id == id, do: nil, else: id

    socket =
      if preview do
        Statements.mark_visited(socket.assigns.current_scope, id)
        load_statements(socket)
      else
        socket
      end

    {:noreply, assign(socket, :preview_id, preview)}
  end

  # The link opens the file in a new tab; the click also marks it as read.
  def handle_event("open", %{"id" => id}, socket) do
    Statements.mark_visited(socket.assigns.current_scope, id)
    {:noreply, load_statements(socket)}
  end

  def handle_event("close_preview", _params, socket) do
    {:noreply, assign(socket, :preview_id, nil)}
  end

  def handle_event("print", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:preview_id, String.to_integer(id)) |> push_event("print", %{})}
  end

  def handle_event("toggle_read", %{"id" => id}, socket) do
    statement = Statements.get!(socket.assigns.current_scope, id)

    case Statements.mark_visited(socket.assigns.current_scope, id, not statement.visited) do
      {:ok, _statement} ->
        {:noreply, load_statements(socket)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Auszug nicht gefunden.")}
    end
  end

  def handle_event("mark_all_read", _params, socket) do
    count = Statements.mark_all_visited(socket.assigns.current_scope)

    {:noreply,
     socket
     |> load_statements()
     |> put_flash(:info, "#{count} #{ngettext("Auszug", "Auszüge", count)} als gelesen markiert.")}
  end

  def handle_event("edit_field", %{"id" => id, "field" => field}, socket) do
    statement = Statements.get!(socket.assigns.current_scope, id)
    field = String.to_existing_atom(field)

    {:noreply,
     socket
     |> assign(:editing, {statement.id, field})
     |> assign(:editing_value, field_value(statement, field))}
  end

  def handle_event("cancel_field", _params, socket) do
    {:noreply, assign(socket, editing: nil, editing_value: "")}
  end

  def handle_event(
        "save_field",
        %{"statement_id" => id, "field" => field, "value" => value},
        socket
      ) do
    field = String.to_existing_atom(field)

    attrs =
      case field do
        :name -> %{"name" => String.trim(value)}
        :statement_date -> %{"statement_date" => blank_to_nil(value)}
      end

    case Statements.update(socket.assigns.current_scope, id, attrs) do
      {:ok, _statement} ->
        {:noreply, socket |> load_statements() |> assign(editing: nil, editing_value: "")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, changeset_error(changeset))}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Auszug nicht gefunden.")}
    end
  end

  def handle_event("move", %{"id" => id, "direction" => direction}, socket) do
    direction = if direction == "up", do: :up, else: :down

    case Statements.move(socket.assigns.current_scope, String.to_integer(id), direction) do
      {:ok, _result} -> {:noreply, load_statements(socket)}
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, "Auszug nicht gefunden.")}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Statements.delete(socket.assigns.current_scope, id) do
      {:ok, _statement} ->
        {:noreply,
         socket
         |> put_flash(:info, "Auszug gelöscht.")
         |> load_statements()
         |> assign(:preview_id, nil)}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Auszug nicht gefunden.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, Statements.error_message(reason))}
    end
  end

  defp load_statements(socket) do
    scope = socket.assigns.current_scope

    opts = [
      account_id: socket.assigns.filter_account_id,
      unvisited: socket.assigns.filter_unvisited
    ]

    groups =
      scope
      |> Statements.list_by_bank(opts)
      |> Enum.sort_by(&elem(&1, 0))

    socket
    |> assign(:groups, groups)
    |> assign(:unvisited, Statements.unvisited_count(scope))
  end

  defp field_value(statement, :name), do: statement.name
  defp field_value(statement, :statement_date), do: date_value(statement.statement_date)

  defp summary(0, 0), do: "Keine Datei ausgewählt."

  defp summary(imported, 0),
    do: "#{imported} #{ngettext("Auszug", "Auszüge", imported)} gespeichert."

  defp summary(imported, skipped),
    do: "#{imported} gespeichert, #{skipped} übersprungen."

  defp changeset_error(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {_field, {message, _opts}} -> message end)
  end

  defp parse_account_id(nil), do: nil
  defp parse_account_id(""), do: nil

  defp parse_account_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp parse_account_id(_), do: nil

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")
  defp format_date(_), do: "—"

  defp date_value(%Date{} = date), do: Date.to_iso8601(date)
  defp date_value(_), do: ""

  defp format_datetime(%NaiveDateTime{} = datetime),
    do: Calendar.strftime(datetime, "%d.%m.%Y %H:%M")

  defp format_datetime(_), do: "—"

  defp format_size(nil), do: "—"
  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{Float.round(bytes / 1024 / 1024, 1)} MB"

  defp error_to_string(:too_large), do: "Datei ist zu groß (max. 20 MB)"
  defp error_to_string(:not_accepted), do: "Nur PDF-Dateien sind erlaubt"
  defp error_to_string(:too_many_files), do: "Maximal 10 Dateien auf einmal"
  defp error_to_string(err), do: to_string(err)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Kontoauszüge
        <:subtitle>PDF-Auszüge lokal ablegen und ansehen</:subtitle>
        <:actions>
          <.link
            id="statement-settings-link"
            navigate={~p"/statements/einstellungen"}
            class="inline-flex h-9 items-center gap-1.5 rounded-lg border border-base-300 bg-base-100 px-3 text-sm font-medium text-base-content/80 shadow-sm transition-colors hover:bg-base-200 hover:text-base-content print:hidden"
          >
            <.icon name="hero-cog-6-tooth-mini" class="size-4" /> Einstellungen
          </.link>
          <.print_button />
        </:actions>
      </.header>

      <div
        :if={@unvisited > 0}
        id="statement-unread-banner"
        class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-primary/30 bg-primary/5 px-4 py-3 print:hidden"
      >
        <p class="text-sm text-base-content/80">
          {@unvisited} {ngettext("ungelesener Auszug", "ungelesene Auszüge", @unvisited)}.
        </p>
        <button
          type="button"
          id="mark-all-read"
          phx-click="mark_all_read"
          class="rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-medium hover:bg-base-200"
        >
          Alle Kontoauszüge als gelesen markieren
        </button>
      </div>

      <form
        id="statement-upload-form"
        phx-change="validate"
        phx-submit="upload"
        class="mb-6 space-y-4 rounded-lg border border-base-300 bg-base-100 p-4 print:hidden"
      >
        <div class="grid gap-3 sm:grid-cols-2">
          <div :if={@accounts != []}>
            <label for="statement-account" class="text-xs text-base-content/70">
              Konto <span class="text-base-content/40">— optional</span>
            </label>
            <select
              id="statement-account"
              name="account_id"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            >
              <option value="">— ohne Konto —</option>
              <option
                :for={account <- @accounts}
                value={account.id}
                selected={@upload_account_id == account.id}
              >
                {account.name}
              </option>
            </select>
          </div>

          <div>
            <label for="statement-date" class="text-xs text-base-content/70">
              Auszugsdatum <span class="text-base-content/40">— optional</span>
            </label>
            <input
              id="statement-date"
              type="date"
              name="statement_date"
              value={date_value(@upload_date)}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
        </div>

        <label
          for={@uploads.pdf.ref}
          phx-drop-target={@uploads.pdf.ref}
          class="block cursor-pointer rounded-lg border-2 border-dashed border-base-300 bg-base-100 p-8 text-center transition hover:border-base-content/30 hover:bg-base-200/50"
        >
          <.icon name="hero-document-arrow-up" class="mx-auto size-8 text-base-content/40" />
          <p class="mt-2 text-sm font-medium">PDF-Auszüge auswählen oder hierher ziehen</p>
          <p class="mt-1 text-xs text-base-content/60">
            Bis zu 10 Dateien, je max. 20 MB. Bereits vorhandene Auszüge werden übersprungen.
          </p>
          <.live_file_input upload={@uploads.pdf} class="sr-only" />
        </label>

        <div :for={entry <- @uploads.pdf.entries} class="rounded-lg border border-base-300 p-3">
          <div class="flex items-center justify-between gap-3">
            <div class="min-w-0 flex-1">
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
          <div :for={err <- upload_errors(@uploads.pdf, entry)} class="mt-2 text-sm text-error">
            {error_to_string(err)}
          </div>
        </div>

        <div :for={err <- upload_errors(@uploads.pdf)} class="text-sm text-error">
          {error_to_string(err)}
        </div>

        <div
          :if={@upload_errors not in [nil, []]}
          class="rounded-md border border-error/30 bg-error/5 p-3"
        >
          <p :for={{name, reason} <- @upload_errors} class="text-sm text-error">
            {name}: {reason}
          </p>
        </div>

        <button
          type="submit"
          disabled={@uploads.pdf.entries == []}
          class="rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-content disabled:cursor-not-allowed disabled:opacity-50"
        >
          Hochladen
        </button>
      </form>

      <form
        :if={@groups != []}
        id="statement-filter"
        phx-change="filter"
        class="mb-4 flex flex-wrap items-center gap-4 print:hidden"
      >
        <select
          name="account_id"
          class="rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
        >
          <option value="">Alle Konten</option>
          <option
            :for={account <- @accounts}
            value={account.id}
            selected={@filter_account_id == account.id}
          >
            {account.name}
          </option>
        </select>
        <label class="flex items-center gap-2 text-sm text-base-content/70">
          <input
            type="checkbox"
            name="unvisited"
            value="true"
            checked={@filter_unvisited}
            class="size-4 rounded border-base-300"
          /> Nur ungelesene
        </label>
      </form>

      <div
        :if={@preview_id}
        id="statement-preview"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <div class="mb-3 flex items-center justify-between gap-3">
          <h2 class="text-sm font-medium">Vorschau</h2>
          <div class="flex items-center gap-2 print:hidden">
            <.link
              id="open-preview"
              href={~p"/statements/#{@preview_id}/file"}
              target="_blank"
              class="rounded-md border border-base-300 px-3 py-1.5 text-xs hover:bg-base-200"
            >
              Öffnen
            </.link>
            <button
              type="button"
              phx-click="print"
              phx-value-id={@preview_id}
              class="rounded-md border border-base-300 px-3 py-1.5 text-xs hover:bg-base-200"
            >
              Drucken
            </button>
            <button
              type="button"
              phx-click="close_preview"
              class="rounded-md border border-base-300 px-3 py-1.5 text-xs hover:bg-base-200"
            >
              Schließen
            </button>
          </div>
        </div>
        <iframe
          src={~p"/statements/#{@preview_id}/file"}
          title="Kontoauszug"
          class="h-[70vh] w-full rounded-md border border-base-300"
        ></iframe>
      </div>

      <div
        :if={@groups == []}
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Kontoauszüge abgelegt.
      </div>

      <section
        :for={{bank, statements} <- @groups}
        id={"statement-bank-#{bank}"}
        class="mb-8"
      >
        <div class="mb-3 flex items-baseline justify-between gap-3">
          <h2 class="text-base font-semibold">{bank}</h2>
          <p class="text-xs text-base-content/50">
            {length(statements)} {ngettext("Auszug", "Auszüge", length(statements))}
          </p>
        </div>

        <div class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
          <article
            :for={statement <- statements}
            id={"statement-#{statement.id}"}
            class="group overflow-hidden rounded-xl border border-base-300 bg-base-100 shadow-sm transition hover:shadow-md"
          >
            <div class="relative aspect-[4/3] overflow-hidden border-b border-base-300 bg-base-200/40">
              <iframe
                src={~p"/statements/#{statement.id}/file"}
                title={"Vorschau #{statement.name}"}
                loading="lazy"
                tabindex="-1"
                class="pointer-events-none h-full w-full"
              ></iframe>
              <.link
                id={"open-thumbnail-#{statement.id}"}
                href={~p"/statements/#{statement.id}/file"}
                target="_blank"
                phx-click="open"
                phx-value-id={statement.id}
                class="absolute inset-0"
                aria-label={"#{statement.name} öffnen"}
              ></.link>
              <span
                :if={not statement.visited}
                class="absolute left-2 top-2 rounded-full bg-primary px-2 py-0.5 text-[11px] font-semibold text-primary-content shadow"
              >
                Neu
              </span>
              <span
                :if={statement.receipt_required}
                title="Die Bank erwartet eine Quittung für diesen Auszug."
                class="absolute right-2 top-2 rounded-full bg-amber-500 px-2 py-0.5 text-[11px] font-semibold text-white shadow"
              >
                Quittung offen
              </span>
            </div>

            <div class="space-y-2 p-3">
              <div>
                <div :if={@editing == {statement.id, :name}} class="print:hidden">
                  <form phx-submit="save_field" class="flex items-center gap-1">
                    <input type="hidden" name="statement_id" value={statement.id} />
                    <input type="hidden" name="field" value="name" />
                    <input
                      type="text"
                      name="value"
                      value={@editing_value}
                      autofocus
                      class="min-w-0 flex-1 rounded border border-base-300 px-2 py-1 text-sm"
                    />
                    <button
                      type="submit"
                      class="rounded bg-primary px-2 py-1 text-xs text-primary-content"
                    >
                      OK
                    </button>
                    <button
                      type="button"
                      phx-click="cancel_field"
                      class="rounded border border-base-300 px-2 py-1 text-xs"
                    >
                      ✕
                    </button>
                  </form>
                </div>
                <div :if={@editing != {statement.id, :name}} class="flex items-start gap-1">
                  <h3 class="min-w-0 flex-1 truncate text-sm font-semibold" title={statement.name}>
                    {statement.name}
                  </h3>
                  <button
                    type="button"
                    phx-click="edit_field"
                    phx-value-id={statement.id}
                    phx-value-field="name"
                    title="Umbenennen"
                    class="shrink-0 text-base-content/40 hover:text-base-content print:hidden"
                  >
                    <.icon name="hero-pencil-mini" class="size-4" />
                  </button>
                </div>

                <div :if={@editing == {statement.id, :statement_date}} class="mt-1 print:hidden">
                  <form phx-submit="save_field" class="flex items-center gap-1">
                    <input type="hidden" name="statement_id" value={statement.id} />
                    <input type="hidden" name="field" value="statement_date" />
                    <input
                      type="date"
                      name="value"
                      value={@editing_value}
                      autofocus
                      class="min-w-0 flex-1 rounded border border-base-300 px-2 py-1 text-xs"
                    />
                    <button
                      type="submit"
                      class="rounded bg-primary px-2 py-1 text-xs text-primary-content"
                    >
                      OK
                    </button>
                    <button
                      type="button"
                      phx-click="cancel_field"
                      class="rounded border border-base-300 px-2 py-1 text-xs"
                    >
                      ✕
                    </button>
                  </form>
                </div>
                <div
                  :if={@editing != {statement.id, :statement_date}}
                  class="flex items-center gap-1 text-xs text-base-content/60"
                >
                  <span>{format_date(statement.statement_date)}</span>
                  <button
                    type="button"
                    phx-click="edit_field"
                    phx-value-id={statement.id}
                    phx-value-field="statement_date"
                    title="Datum bearbeiten"
                    class="text-base-content/40 hover:text-base-content print:hidden"
                  >
                    <.icon name="hero-calendar-days-mini" class="size-3.5" />
                  </button>
                  <span :if={statement.statement_number && statement.statement_year}>
                    · Nr. {statement.statement_number}/{statement.statement_year}
                  </span>
                  <span :if={statement.imported}>· Importiert</span>
                </div>
              </div>

              <div class="flex items-center justify-between gap-2 text-xs text-base-content/60">
                <span class="truncate">{(statement.account && statement.account.name) || "—"}</span>
                <span class="whitespace-nowrap tabular-nums">{format_size(statement.byte_size)}</span>
              </div>

              <div class="flex flex-wrap items-center gap-1.5 print:hidden">
                <button
                  type="button"
                  id={"preview-statement-#{statement.id}"}
                  phx-click="preview"
                  phx-value-id={statement.id}
                  class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                >
                  Vorschau
                </button>
                <.link
                  id={"open-statement-#{statement.id}"}
                  href={~p"/statements/#{statement.id}/file"}
                  target="_blank"
                  phx-click="open"
                  phx-value-id={statement.id}
                  class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                >
                  Öffnen
                </.link>
                <button
                  type="button"
                  id={"read-statement-#{statement.id}"}
                  phx-click="toggle_read"
                  phx-value-id={statement.id}
                  class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                >
                  {if statement.visited, do: "Ungelesen", else: "Gelesen"}
                </button>
                <button
                  type="button"
                  phx-click="move"
                  phx-value-id={statement.id}
                  phx-value-direction="up"
                  title="Nach oben"
                  class="rounded-md border border-base-300 px-1.5 py-1 text-xs hover:bg-base-200"
                >
                  ↑
                </button>
                <button
                  type="button"
                  phx-click="move"
                  phx-value-id={statement.id}
                  phx-value-direction="down"
                  title="Nach unten"
                  class="rounded-md border border-base-300 px-1.5 py-1 text-xs hover:bg-base-200"
                >
                  ↓
                </button>
                <button
                  type="button"
                  phx-click="delete"
                  phx-value-id={statement.id}
                  data-confirm="Auszug löschen?"
                  class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                >
                  Löschen
                </button>
              </div>

              <p class="text-[11px] text-base-content/40">
                {format_datetime(statement.inserted_at)} · {statement.filename}
              </p>
            </div>
          </article>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
