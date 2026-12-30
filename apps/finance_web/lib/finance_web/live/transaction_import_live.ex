defmodule FinanceWeb.TransactionImportLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Transactions.Import

  @impl true
  def mount(_params, _session, socket) do
    accounts = Accounts.list_accounts(socket.assigns.current_scope)

    socket =
      socket
      |> assign(result: nil)
      |> assign(accounts: accounts)
      |> assign(selected_account_id: default_account_id(accounts))
      |> allow_upload(:csv,
        accept:
          ~w(.csv .qif .ofx .qfx .sta .mt940 .940 .xml .plist text/csv application/x-ofx application/x-qif text/xml application/xml application/x-plist),
        max_entries: 1,
        max_file_size: 5_000_000
      )

    {:ok, socket}
  end

  # Pre-select the only account when the user has just one — otherwise the
  # form starts unselected and the user picks explicitly.
  defp default_account_id([%{id: id}]), do: id
  defp default_account_id(_), do: nil

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply, assign(socket, :selected_account_id, parse_account_id(params["account_id"]))}
  end

  def handle_event("cancel-upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :csv, ref)}
  end

  def handle_event("import", _params, socket) do
    account_id = socket.assigns.selected_account_id

    [result] =
      consume_uploaded_entries(socket, :csv, fn %{path: path}, entry ->
        binary = File.read!(path)

        {:ok,
         Import.import(binary, entry.client_name,
           account_id: account_id,
           user_id: socket.assigns.current_scope.user.id
         )}
      end)

    {:noreply, assign(socket, result: result)}
  end

  defp parse_account_id(""), do: nil
  defp parse_account_id(nil), do: nil

  defp parse_account_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> id
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Datei-Import
        <:subtitle>
          DKB, Hibiscus, MoneyMoney, PayPal, Crypto.com-Karte, QIF, OFX/QFX, MT940 oder camt importieren
        </:subtitle>
      </.header>

      <div class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4 text-sm">
        <p class="font-medium">Direkt aus MoneyMoney umziehen</p>
        <p class="mt-1 text-base-content/70">
          Eine MoneyMoney-Datenbank enthält Konten, Kategorien, Regeln, Umsätze,
          Splits, Depots und Empfänger in einer Datei.
          <.link
            navigate={~p"/transactions/import/moneymoney"}
            class="font-medium text-primary hover:underline"
          >
            MoneyMoney-Datenbank importieren &rarr;
          </.link>
        </p>
      </div>

      <form id="csv-upload-form" phx-change="validate" phx-submit="import" class="space-y-4">
        <div :if={@accounts != []}>
          <label for="import-account" class="text-xs text-base-content/70">
            Zielkonto
            <span class="text-base-content/40">
              — optional. Importierte Buchungen werden diesem Konto zugewiesen.
            </span>
          </label>
          <select
            id="import-account"
            name="account_id"
            class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          >
            <option value="">— ohne Konto-Zuordnung —</option>
            <option
              :for={a <- @accounts}
              value={a.id}
              selected={@selected_account_id == a.id}
            >
              {a.name}{if a.bank, do: " · #{a.bank}"}
            </option>
          </select>
        </div>

        <div
          :if={@accounts == []}
          class="rounded-md border border-base-300 bg-base-200/40 p-3 text-sm"
        >
          <.icon name="hero-information-circle" class="size-4 align-text-bottom text-base-content/60" />
          Noch keine Konten angelegt — Buchungen werden ohne Konto-Zuordnung importiert.
          <.link navigate={~p"/accounts"} class="font-medium text-primary hover:underline">
            Jetzt Konto anlegen
          </.link>
        </div>

        <label
          for={@uploads.csv.ref}
          phx-drop-target={@uploads.csv.ref}
          class="block cursor-pointer rounded-lg border-2 border-dashed border-base-300 bg-base-100 p-8 text-center transition hover:border-base-content/30 hover:bg-base-200/50"
        >
          <.icon name="hero-arrow-up-tray" class="mx-auto size-8 text-base-content/40" />
          <p class="mt-2 text-sm font-medium">
            Datei auswählen oder hierher ziehen
          </p>
          <p class="mt-1 text-xs text-base-content/60">
            CSV (DKB, Hibiscus, MoneyMoney, PayPal, Crypto.com-Karte), MoneyMoney-plist (Umsätze, Konten, Depot, Kategorien),
            QIF, OFX/QFX, MT940 oder camt.052/.053 XML.
            Vorhandene Kategorien werden übernommen, der Rest klassifiziert.
          </p>
          <.live_file_input upload={@uploads.csv} class="sr-only" />
        </label>

        <div :for={entry <- @uploads.csv.entries} class="rounded-lg border border-base-300 p-3">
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
          <div :for={err <- upload_errors(@uploads.csv, entry)} class="mt-2 text-sm text-error">
            {error_to_string(err)}
          </div>
        </div>

        <div :for={err <- upload_errors(@uploads.csv)} class="text-sm text-error">
          {error_to_string(err)}
        </div>

        <button
          type="submit"
          disabled={@uploads.csv.entries == []}
          class="rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-content disabled:cursor-not-allowed disabled:opacity-50"
        >
          Importieren
        </button>
      </form>

      <div :if={@result} class="mt-8 space-y-3">
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="flex items-baseline gap-3">
            <div id="import-imported" class="text-2xl font-semibold">{@result.imported}</div>
            <div class="text-sm text-base-content/70">Zeilen importiert</div>
          </div>
          <div class="mt-1 text-xs text-base-content/60">
            Format: {format_label(@result.format)}
          </div>
          <div
            :if={@result.skipped > 0}
            id="import-skipped"
            class="mt-1 flex items-baseline gap-3"
          >
            <div class="text-2xl font-semibold">{@result.skipped}</div>
            <div class="text-sm text-base-content/70">
              bereits vorhanden, übersprungen
            </div>
          </div>
          <div :if={@result.errors != []} class="mt-1 flex items-baseline gap-3">
            <div class="text-2xl font-semibold text-error">{length(@result.errors)}</div>
            <div class="text-sm text-base-content/70">Zeilen fehlerhaft</div>
          </div>
        </div>

        <div :if={@result.errors != []} class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="mb-2 text-sm font-medium">Fehlerhafte Zeilen</div>
          <ul class="space-y-1 text-sm">
            <li :for={{line, reason} <- @result.errors} class="text-base-content/70">
              <span class="font-mono text-xs text-base-content/50">Zeile {line}:</span>
              {reason}
            </li>
          </ul>
        </div>

        <div :if={@result.imported > 0}>
          <.link
            navigate={~p"/transactions"}
            class="text-sm font-medium text-primary hover:underline"
          >
            Importierte Transaktionen ansehen &rarr;
          </.link>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp error_to_string(:too_large), do: "Datei ist zu groß (max. 5 MB)"

  defp error_to_string(:not_accepted),
    do: "Nur CSV, MoneyMoney-plist, QIF, OFX/QFX, MT940 oder camt-XML sind erlaubt"

  defp error_to_string(:too_many_files), do: "Nur eine Datei auf einmal"
  defp error_to_string(err), do: to_string(err)

  defp format_label(:dkb), do: "DKB"
  defp format_label(:hibiscus), do: "Hibiscus"
  defp format_label(:moneymoney), do: "MoneyMoney (Umsätze)"
  defp format_label(:moneymoney_accounts), do: "MoneyMoney (Konten)"
  defp format_label(:moneymoney_portfolio), do: "MoneyMoney (Depot)"
  defp format_label(:moneymoney_categories), do: "MoneyMoney (Kategorien)"
  defp format_label(:qif), do: "QIF"
  defp format_label(:ofx), do: "OFX/QFX"
  defp format_label(:mt940), do: "MT940"
  defp format_label(:camt), do: "camt"
  defp format_label(:paypal), do: "PayPal"
  defp format_label(:crypto_com_card), do: "Crypto.com-Karte"
  defp format_label(:csv), do: "CSV"
  defp format_label(_), do: "Unbekannt"

  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{Float.round(bytes / 1024 / 1024, 1)} MB"
end
