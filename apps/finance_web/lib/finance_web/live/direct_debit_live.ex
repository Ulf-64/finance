defmodule FinanceWeb.DirectDebitLive do
  @moduledoc """
  SEPA direct debit collections with the user as creditor.

  Collections are drafted locally. PSD2 cannot submit direct debits, so the
  drafts are exported as a pain.008 file which is handed to the bank. A
  pain.008 file can also be imported to create mandates and drafts.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.Accounts
  alias Finance.DirectDebits
  alias Finance.DirectDebits.Collection

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(form: nil, editing: nil, result: nil)
      |> assign(accounts: creditor_accounts(socket.assigns.current_scope))
      |> assign(mandates: DirectDebits.list_active_mandates(socket.assigns.current_scope))
      |> allow_upload(:pain008,
        accept: ~w(.xml application/xml text/xml),
        max_entries: 1,
        max_file_size: 5_000_000
      )
      |> load()

    {:ok, socket}
  end

  defp creditor_accounts(scope) do
    scope |> Accounts.list_accounts() |> Enum.filter(&is_binary(&1.iban))
  end

  defp load(socket) do
    collections = DirectDebits.list_collections(socket.assigns.current_scope)

    assign(socket,
      collections: collections,
      drafts: Enum.filter(collections, &Collection.draft?/1)
    )
  end

  defp open_form(socket, collection, attrs \\ %{}) do
    changeset =
      DirectDebits.change_collection_with_mandate(
        socket.assigns.current_scope,
        collection,
        attrs
      )

    assign(socket, editing: collection, form: to_form(changeset))
  end

  @impl true
  def handle_event("new", _params, socket) do
    defaults = %{
      "collection_date" => Date.utc_today(),
      "account_id" => if(match?([_], socket.assigns.accounts), do: hd(socket.assigns.accounts).id)
    }

    {:noreply, open_form(socket, %Collection{}, defaults)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    collection = DirectDebits.get_collection!(socket.assigns.current_scope, id)
    {:noreply, open_form(socket, collection)}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, form: nil, editing: nil)}

  def handle_event("validate", %{"collection" => attrs}, socket) do
    changeset =
      DirectDebits.change_collection_with_mandate(
        socket.assigns.current_scope,
        socket.assigns.editing,
        attrs
      )
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"collection" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        %Collection{id: nil} -> DirectDebits.create_collection(scope, attrs)
        collection -> DirectDebits.update_collection(scope, collection, attrs)
      end

    case result do
      {:ok, _collection} ->
        {:noreply,
         socket
         |> put_flash(:info, "Lastschrift im Entwurf gespeichert.")
         |> assign(form: nil, editing: nil)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    collection = DirectDebits.get_collection!(scope, id)

    socket =
      case DirectDebits.delete_collection(scope, collection) do
        {:ok, _collection} -> put_flash(socket, :info, "Lastschrift gelöscht.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event("cancel-upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :pain008, ref)}
  end

  def handle_event("import", params, socket) do
    account_id = parse_account_id(params["account_id"])

    [result] =
      consume_uploaded_entries(socket, :pain008, fn %{path: path}, _entry ->
        binary = File.read!(path)

        {:ok,
         DirectDebits.import_pain008(socket.assigns.current_scope, binary, account_id: account_id)}
      end)

    {:noreply, socket |> assign(result: result) |> load()}
  end

  defp parse_account_id(""), do: nil
  defp parse_account_id(nil), do: nil
  defp parse_account_id(value) when is_binary(value), do: String.to_integer(value)

  defp error_message(:missing_account),
    do: "Bitte ein Auftraggeberkonto auswählen, auf das der Betrag eingeht."

  defp error_message(:account_not_found), do: "Konto nicht gefunden."

  defp error_message(:missing_mandate), do: "Bitte ein Mandat auswählen."

  defp error_message(:mandate_not_found), do: "Mandat nicht gefunden."

  defp error_message(:mandate_inactive),
    do: "Dieses Mandat ist inaktiv. Ein Widerruf lässt keine neuen Einzüge zu."

  defp error_message(:collection_not_found), do: "Lastschrift nicht gefunden."

  defp error_message(:not_a_draft),
    do: "Diese Lastschrift wurde bereits exportiert und kann nicht mehr geändert werden."

  defp error_message(reason), do: "Lastschrift fehlgeschlagen: #{inspect(reason)}"

  defp status_label("draft"), do: "Entwurf"
  defp status_label("exported"), do: "Exportiert"
  defp status_label(other), do: other

  defp status_class("exported"), do: "bg-success/10 text-success"
  defp status_class(_status), do: "bg-warning/10 text-warning"

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp mandate_options(mandates) do
    Enum.map(mandates, fn m ->
      {"#{m.debtor_name} · #{m.debtor_iban} · Mandat #{m.mandate_reference}", m.id}
    end)
  end

  defp sequence_options do
    [
      {"Folgelastschrift (RCUR)", "RCUR"},
      {"Erstlastschrift (FRST)", "FRST"},
      {"Letzte Lastschrift (FNAL)", "FNAL"},
      {"Einmallastschrift (OOFF)", "OOFF"}
    ]
  end

  defp drafts_total(drafts) do
    Enum.reduce(drafts, Decimal.new(0), &Decimal.add(&2, &1.amount || 0))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.PaymentsLive} help_for={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>Lastschriften einziehen und als pain.008 an die Bank geben</:subtitle>
        <:actions>
          <button
            :if={@mandates != []}
            id="new-collection"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            + Lastschrift
          </button>
        </:actions>
      </.header>

      <.payment_tabs active={:direct_debits} />

      <div
        :if={@mandates == []}
        id="direct-debits-no-mandate"
        class="mb-6 rounded-lg border border-base-300 bg-base-200/40 p-4 text-sm"
      >
        <.icon name="hero-information-circle" class="size-4 align-text-bottom text-base-content/60" />
        Für Lastschriften brauchst du mindestens ein Mandat. Lege es unter
        <.link navigate={~p"/payments/mandates"} class="font-medium text-primary hover:underline">
          Mandate
        </.link>
        an oder importiere eine pain.008-Datei.
      </div>

      <div :if={@form} class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-3 text-sm font-medium">
          {if @editing.id, do: "Lastschrift bearbeiten", else: "Neue Lastschrift"}
        </h2>

        <.form for={@form} id="collection-form" phx-change="validate" phx-submit="save">
          <.input
            field={@form[:mandate_id]}
            type="select"
            label="Mandat"
            prompt="— Mandat wählen —"
            options={mandate_options(@mandates)}
          />

          <.input
            field={@form[:account_id]}
            type="select"
            label="Auftraggeberkonto (Ziel des Einzugs)"
            prompt="— Konto wählen —"
            options={account_options(@accounts)}
          />

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:amount]}
              type="number"
              label="Betrag (€)"
              step="0.01"
              min="0.01"
              class={input_class() <> " tabular-nums"}
              required
            />
            <.input
              field={@form[:collection_date]}
              type="date"
              label="Fällig am"
              required
            />
          </div>

          <.input field={@form[:remittance]} label="Verwendungszweck" maxlength="140" />

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:end_to_end_id]}
              label="End-to-End-Referenz (optional)"
              class={input_class() <> " font-mono"}
            />
            <.input
              field={@form[:sequence_type]}
              type="select"
              label="Sequenz (aus dem Mandat)"
              options={sequence_options()}
              disabled
            />
          </div>

          <p class="my-3 text-xs text-base-content/60">
            Zahlungspflichtiger, IBAN, Mandatsdatum und Sequenz kommen aus dem Mandat.
            Nach dem Export ist die Lastschrift nicht mehr änderbar.
          </p>

          <div class="flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              phx-click="cancel"
              class="rounded-md px-3 py-1.5 text-sm text-base-content/70 transition hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <section id="pain008-import" class="mb-8 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-1 text-sm font-medium">pain.008 importieren</h2>
        <p class="mb-3 text-xs text-base-content/60">
          Liest die Mandate und Lastschriften aus einer SEPA-pain.008-Datei. Nichts davon
          wird an die Bank gesendet — die Einzüge entstehen als Entwürfe.
        </p>

        <form id="pain008-upload-form" phx-submit="import" class="space-y-3">
          <div :if={@accounts != []}>
            <label for="pain008-account" class="text-xs text-base-content/70">
              Auftraggeberkonto, falls die Datei keines der Konten nennt
            </label>
            <select
              id="pain008-account"
              name="account_id"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            >
              <option value="">— automatisch aus der Datei —</option>
              <option :for={a <- @accounts} value={a.id}>{a.name} · {a.iban}</option>
            </select>
          </div>

          <label
            for={@uploads.pain008.ref}
            phx-drop-target={@uploads.pain008.ref}
            class="block cursor-pointer rounded-lg border-2 border-dashed border-base-300 bg-base-100 p-6 text-center transition hover:border-base-content/30 hover:bg-base-200/50"
          >
            <.icon name="hero-arrow-up-tray" class="mx-auto size-6 text-base-content/40" />
            <span class="mt-1 block text-sm">pain.008-XML auswählen oder hierher ziehen</span>
            <.live_file_input upload={@uploads.pain008} class="sr-only" />
          </label>

          <div :for={entry <- @uploads.pain008.entries} class="flex items-center gap-3 text-sm">
            <span class="min-w-0 flex-1 truncate">{entry.client_name}</span>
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

          <div :for={err <- upload_errors(@uploads.pain008)} class="text-sm text-error">
            {error_to_string(err)}
          </div>

          <button
            type="submit"
            disabled={@uploads.pain008.entries == []}
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content disabled:cursor-not-allowed disabled:opacity-50"
          >
            Importieren
          </button>
        </form>

        <div
          :if={@result}
          id="pain008-result"
          class="mt-4 rounded-md border border-base-300 p-3 text-sm"
        >
          <div class="flex flex-wrap items-baseline gap-x-4 gap-y-1">
            <span>
              <span class="text-lg font-semibold">{@result.imported}</span> Lastschriften übernommen
            </span>
            <span :if={@result.mandates > 0} class="text-base-content/60">
              {@result.mandates} {if @result.mandates == 1, do: "Mandat", else: "Mandate"}
            </span>
            <span :if={@result.skipped > 0} class="text-base-content/60">
              {@result.skipped} bereits vorhanden
            </span>
          </div>
          <ul :if={@result.errors != []} class="mt-2 space-y-1 text-xs text-error">
            <li :for={{line, reason} <- @result.errors}>Eintrag {line}: {reason}</li>
          </ul>
        </div>
      </section>

      <div :if={@drafts != []} class="mb-3 flex flex-wrap items-center gap-2">
        <a
          id="export-direct-debits"
          href={~p"/payments/direct-debits/export"}
          class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
        >
          pain.008 exportieren
        </a>
        <span class="text-xs text-base-content/60">
          {length(@drafts)} {if length(@drafts) == 1, do: "Entwurf", else: "Entwürfe"} · {Format.amount(
            drafts_total(@drafts)
          )}
        </span>
      </div>

      <div
        :if={@collections == []}
        id="direct-debits-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Lastschriften. Lege eine an oder importiere eine pain.008-Datei.
      </div>

      <div
        :if={@collections != []}
        id="direct-debits"
        class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100"
      >
        <div
          :for={c <- @collections}
          id={"collection-#{c.id}"}
          class="flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50"
        >
          <div class="min-w-0 flex-1">
            <div class="truncate font-medium">{c.debtor_name}</div>
            <div class="truncate font-mono text-xs text-base-content/60">
              {c.debtor_iban} · Mandat {c.mandate_reference}
            </div>
            <div class="text-xs text-base-content/50">
              {if c.account, do: c.account.name, else: "—"} · fällig {format_date(c.collection_date)}
              <span :if={c.remittance}>· {c.remittance}</span>
            </div>
          </div>
          <div class="text-right">
            <div class="font-mono text-sm tabular-nums">{Format.amount(c.amount)}</div>
            <span class={[
              "mt-1 inline-block rounded-full px-2 py-0.5 text-xs font-medium",
              status_class(c.status)
            ]}>
              {status_label(c.status)}
            </span>
          </div>
          <div :if={Collection.draft?(c)} class="flex gap-1">
            <button
              type="button"
              phx-click="edit"
              phx-value-id={c.id}
              title="Bearbeiten"
              class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-pencil-square" class="size-4" />
            </button>
            <button
              type="button"
              phx-click="delete"
              phx-value-id={c.id}
              data-confirm="Lastschrift löschen?"
              title="Löschen"
              class="rounded p-1 text-base-content/60 transition hover:bg-error/10 hover:text-error"
            >
              <.icon name="hero-trash" class="size-4" />
            </button>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp error_to_string(:too_large), do: "Datei ist zu groß (max. 5 MB)"
  defp error_to_string(:not_accepted), do: "Nur XML-Dateien sind erlaubt"
  defp error_to_string(:too_many_files), do: "Nur eine Datei auf einmal"
  defp error_to_string(err), do: to_string(err)
end
