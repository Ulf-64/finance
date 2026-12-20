defmodule FinanceWeb.MerchantLive do
  @moduledoc """
  Manages the logos behind the tiles in the transaction list.

  Lists every merchant that actually appears in the user's bookings — derived
  from the payee text via `MerchantIcon.key/1`, not from a separate table — with
  its current tile, an upload, and a delete.

  Two ways to fill it, and the split is deliberate: "Logos laden" prefills the
  handful of chains with hand-verified URLs, uploading covers the rest. Most
  retail sites are bot-protected or JavaScript-rendered, so a browser (the user)
  is the only reliable fetcher for the long tail.
  """
  use FinanceWeb, :live_view

  alias Finance.Merchants
  alias Finance.Merchants.Catalog
  alias Finance.Merchants.Icon
  alias Finance.Transactions
  alias FinanceWeb.MerchantIcon

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:selected, nil)
     |> allow_upload(:logo,
       accept: ~w(.png .jpg .jpeg .svg .ico .webp .gif),
       max_entries: 1,
       max_file_size: Icon.max_bytes()
     )
     |> load_merchants()}
  end

  @impl true
  def handle_event("select", %{"key" => key}, socket) do
    {:noreply, assign(socket, :selected, key)}
  end

  def handle_event("cancel_select", _params, socket) do
    {:noreply, assign(socket, :selected, nil)}
  end

  # phx-change on the form is required for live uploads even when there's
  # nothing to do with the params yet.
  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :logo, ref)}
  end

  def handle_event("save_upload", _params, socket) do
    key = socket.assigns.selected

    results =
      consume_uploaded_entries(socket, :logo, fn %{path: path}, entry ->
        data = File.read!(path)
        {:ok, Merchants.store_upload(socket.assigns.current_scope, key, data, entry.client_type)}
      end)

    socket =
      case results do
        [{:ok, _icon}] ->
          socket
          |> put_flash(:info, "Logo für „#{key}“ gespeichert.")
          |> assign(:selected, nil)

        [{:error, reason}] ->
          put_flash(socket, :error, "Logo abgelehnt: #{upload_error(reason)}")

        [] ->
          put_flash(socket, :error, "Keine Datei ausgewählt.")
      end

    {:noreply, load_merchants(socket)}
  end

  def handle_event("delete_icon", %{"key" => key}, socket) do
    :ok = Merchants.delete(socket.assigns.current_scope, key)

    {:noreply,
     socket
     |> put_flash(:info, "Logo entfernt — es gilt wieder das Monogramm.")
     |> load_merchants()}
  end

  def handle_event("fetch_catalog", _params, socket) do
    %{stored: stored, skipped: skipped, errors: errors} =
      Merchants.fetch_catalog(socket.assigns.current_scope)

    {:noreply,
     socket
     |> put_flash(:info, catalog_message(stored, skipped, errors))
     |> load_merchants()}
  end

  ## Assigns

  defp load_merchants(socket) do
    scope = socket.assigns.current_scope
    icons = Merchants.list(scope)

    # Every merchant the user actually has bookings for, most frequent first —
    # that's the order in which fixing a logo pays off.
    merchants =
      scope
      |> Transactions.list_transactions(splits: :counted)
      |> Enum.flat_map(fn t ->
        case MerchantIcon.key(t) do
          nil -> []
          key -> [key]
        end
      end)
      |> Enum.frequencies()
      |> Enum.map(fn {key, count} ->
        %{key: key, count: count, icon: Map.get(icons, key), curated?: Catalog.url(key) != nil}
      end)
      |> Enum.sort_by(&{-&1.count, &1.key})

    socket
    |> assign(:merchants, merchants)
    |> assign(:icons, icons)
  end

  defp catalog_message(stored, skipped, []) do
    "#{stored} #{ngettext("Logo", "Logos", stored)} geladen" <>
      if skipped > 0, do: ", #{skipped} eigene Uploads unangetastet.", else: "."
  end

  defp catalog_message(stored, _skipped, errors) do
    failed = Enum.map_join(errors, ", ", fn {key, _reason} -> key end)
    "#{stored} #{ngettext("Logo", "Logos", stored)} geladen. Nicht abrufbar: #{failed}."
  end

  defp upload_error({:unsupported_type, type}), do: "Dateityp #{type} wird nicht unterstützt."
  defp upload_error(:not_an_image), do: "Die Datei ist kein Bild."
  defp upload_error({:too_large, _}), do: "Die Datei ist zu groß."
  defp upload_error(:empty), do: "Die Datei ist leer."
  defp upload_error(other), do: inspect(other)

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Händler
        <:subtitle>Logos für die Kacheln in der Buchungsliste</:subtitle>
        <:actions>
          <button
            :if={!@demo_mode?}
            type="button"
            id="fetch-catalog-button"
            phx-click="fetch_catalog"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            <.icon name="hero-arrow-down-tray-mini" class="size-4 align-text-bottom" />
            Logos laden ({length(Catalog.keys())})
          </button>
        </:actions>
      </.header>

      <p class="mb-4 text-sm text-base-content/70">
        „Logos laden“ holt {length(Catalog.keys())} geprüfte Ketten-Logos. Alles andere lädst du
        selbst hoch — bei lokalen Händlern gibt es nichts abzurufen, und viele Ketten sperren
        automatische Zugriffe aus. Eigene Uploads werden nie überschrieben.
      </p>

      <div
        :if={@merchants == []}
        class="rounded-lg border border-dashed border-base-300 px-4 py-8 text-center text-sm text-base-content/60"
      >
        Noch keine Buchungen — sobald Umsätze da sind, erscheinen hier die Händler.
      </div>

      <div
        :if={@merchants != []}
        class="rounded-lg border border-base-300 bg-base-100 overflow-hidden"
      >
        <ul class="divide-y divide-base-300">
          <li
            :for={m <- @merchants}
            id={"merchant-#{m.key}"}
            class="flex flex-wrap items-center gap-3 px-4 py-3"
          >
            <img
              :if={m.icon}
              src={MerchantIcon.icon_path(m.key, m.icon)}
              alt=""
              class="size-9 shrink-0 rounded-lg bg-white object-contain p-0.5 ring-1 ring-inset ring-base-300"
            />
            <div
              :if={is_nil(m.icon)}
              class="merchant-avatar grid size-9 shrink-0 place-items-center rounded-lg text-xs font-semibold"
              style={"--merchant-hue: #{MerchantIcon.hue(m.key)}"}
            >
              {MerchantIcon.initials(m.key)}
            </div>

            <div class="min-w-0 flex-1">
              <div class="text-sm font-medium">{m.key}</div>
              <div class="text-xs text-base-content/60">
                {m.count} {ngettext("Buchung", "Buchungen", m.count)}
                <span :if={m.icon}>· {source_label(m.icon.source)}</span>
                <span :if={is_nil(m.icon) and m.curated?}>· im Katalog, noch nicht geladen</span>
              </div>
            </div>

            <div class="flex shrink-0 items-center gap-2">
              <button
                type="button"
                phx-click="select"
                phx-value-key={m.key}
                class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
              >
                {if m.icon, do: "Ersetzen", else: "Logo hochladen"}
              </button>
              <button
                :if={m.icon}
                type="button"
                phx-click="delete_icon"
                phx-value-key={m.key}
                data-confirm={"Logo für „#{m.key}\" entfernen?"}
                class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
              >
                Entfernen
              </button>
            </div>

            <%!-- Upload panel, inline under the merchant it belongs to. --%>
            <form
              :if={@selected == m.key && !@demo_mode?}
              id="upload-form"
              phx-change="validate_upload"
              phx-submit="save_upload"
              class="w-full rounded-md border border-base-300 bg-base-200/50 p-3"
            >
              <label class="text-xs text-base-content/70">
                Bilddatei für „{m.key}“ — PNG, SVG, ICO, JPEG oder WebP, max. {div(
                  Icon.max_bytes(),
                  1000
                )} KB
              </label>
              <.live_file_input upload={@uploads.logo} class="mt-2 block w-full text-sm" />

              <p
                :for={err <- upload_errors(@uploads.logo)}
                class="mt-1 text-xs text-error"
              >
                {error_to_string(err)}
              </p>

              <div :for={entry <- @uploads.logo.entries} class="mt-2 flex items-center gap-3">
                <.live_img_preview entry={entry} class="size-9 rounded-lg object-contain" />
                <span class="text-xs text-base-content/60">{entry.client_name}</span>
                <button
                  type="button"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  class="text-xs text-base-content/60 underline hover:text-base-content"
                >
                  entfernen
                </button>
                <p :for={err <- upload_errors(@uploads.logo, entry)} class="text-xs text-error">
                  {error_to_string(err)}
                </p>
              </div>

              <div class="mt-3 flex gap-2">
                <button
                  type="submit"
                  disabled={@uploads.logo.entries == []}
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 disabled:opacity-40"
                >
                  Speichern
                </button>
                <button
                  type="button"
                  phx-click="cancel_select"
                  class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
                >
                  Abbrechen
                </button>
              </div>
            </form>
          </li>
        </ul>
      </div>
    </Layouts.app>
    """
  end

  defp source_label("upload"), do: "eigener Upload"
  defp source_label("fetch"), do: "aus dem Katalog geladen"
  defp source_label(other), do: other

  defp error_to_string(:too_large), do: "Datei ist zu groß."
  defp error_to_string(:too_many_files), do: "Nur eine Datei."
  defp error_to_string(:not_accepted), do: "Dateityp wird nicht unterstützt."
  defp error_to_string(other), do: inspect(other)
end
