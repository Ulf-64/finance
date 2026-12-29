defmodule FinanceWeb.DepotLive do
  use FinanceWeb, :live_view

  alias Finance.Banking
  alias Finance.Depot
  alias Finance.Depots
  alias Finance.Holding

  @impl true
  def mount(_params, _session, socket) do
    today = Date.utc_today()

    {:ok,
     socket
     |> assign(:depot_editing, nil)
     |> assign(:depot_form, nil)
     |> assign(:holding_editing, nil)
     |> assign(:holding_form, nil)
     |> assign(:holding_depot, nil)
     |> assign(:broker_sync, nil)
     |> assign(:fints_syncing, false)
     |> assign(:tan, nil)
     |> assign(:tan_task, nil)
     |> assign(:portfolio_days, 90)
     |> assign(:portfolio_from, Date.add(today, -90))
     |> assign(:portfolio_to, today)
     |> load_data()}
  end

  ## Depot events

  @impl true
  def handle_event("new_depot", _params, socket) do
    {:noreply,
     socket
     |> assign(:depot_editing, :new)
     |> assign(:depot_form, to_form(Depots.change_depot(%Depot{})))}
  end

  def handle_event("edit_depot", %{"id" => id}, socket) do
    depot = Depots.get_depot!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:depot_editing, depot.id)
     |> assign(:depot_form, to_form(Depots.change_depot(depot)))}
  end

  def handle_event("cancel_depot", _params, socket) do
    {:noreply, assign(socket, depot_editing: nil, depot_form: nil)}
  end

  def handle_event("validate_depot", %{"depot" => attrs}, socket) do
    depot =
      if socket.assigns.depot_editing == :new,
        do: %Depot{},
        else: Depots.get_depot!(socket.assigns.current_scope, socket.assigns.depot_editing)

    changeset = depot |> Depots.change_depot(attrs) |> Map.put(:action, :validate)
    {:noreply, assign(socket, :depot_form, to_form(changeset))}
  end

  def handle_event("save_depot", %{"depot" => attrs}, socket) do
    result =
      case socket.assigns.depot_editing do
        :new ->
          Depots.create_depot(socket.assigns.current_scope, attrs)

        id when is_integer(id) ->
          Depots.update_depot(Depots.get_depot!(socket.assigns.current_scope, id), attrs)
      end

    case result do
      {:ok, _depot} ->
        {:noreply,
         socket
         |> put_flash(:info, "Depot gespeichert.")
         |> assign(depot_editing: nil, depot_form: nil)
         |> load_data()}

      {:error, changeset} ->
        {:noreply, assign(socket, :depot_form, to_form(changeset))}
    end
  end

  def handle_event("delete_depot", %{"id" => id}, socket) do
    {:ok, _} = Depots.delete_depot(Depots.get_depot!(socket.assigns.current_scope, id))

    {:noreply,
     socket
     |> put_flash(:info, "Depot gelöscht.")
     |> load_data()}
  end

  ## Holding events

  def handle_event("new_holding", %{"depot_id" => depot_id}, socket) do
    depot = Depots.get_depot!(socket.assigns.current_scope, depot_id)

    {:noreply,
     socket
     |> assign(:holding_editing, :new)
     |> assign(:holding_depot, depot)
     |> assign(:holding_form, to_form(Depots.change_holding(%Holding{})))}
  end

  def handle_event("edit_holding", %{"id" => id}, socket) do
    holding = Depots.get_holding!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:holding_editing, holding.id)
     |> assign(:holding_depot, Depots.get_depot!(socket.assigns.current_scope, holding.depot_id))
     |> assign(:holding_form, to_form(Depots.change_holding(holding)))}
  end

  def handle_event("cancel_holding", _params, socket) do
    {:noreply, assign(socket, holding_editing: nil, holding_form: nil, holding_depot: nil)}
  end

  def handle_event("validate_holding", %{"holding" => attrs}, socket) do
    holding =
      case socket.assigns.holding_editing do
        :new -> %Holding{}
        id when is_integer(id) -> Depots.get_holding!(socket.assigns.current_scope, id)
      end

    changeset = holding |> Depots.change_holding(attrs) |> Map.put(:action, :validate)
    {:noreply, assign(socket, :holding_form, to_form(changeset))}
  end

  def handle_event("save_holding", %{"holding" => attrs}, socket) do
    result =
      case socket.assigns.holding_editing do
        :new ->
          Depots.create_holding(socket.assigns.holding_depot, attrs)

        id when is_integer(id) ->
          Depots.update_holding(Depots.get_holding!(socket.assigns.current_scope, id), attrs)
      end

    case result do
      {:ok, _holding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Position gespeichert.")
         |> assign(holding_editing: nil, holding_form: nil, holding_depot: nil)
         |> load_data()}

      {:error, changeset} ->
        {:noreply, assign(socket, :holding_form, to_form(changeset))}
    end
  end

  def handle_event("delete_holding", %{"id" => id}, socket) do
    {:ok, _} = Depots.delete_holding(Depots.get_holding!(socket.assigns.current_scope, id))

    {:noreply,
     socket
     |> put_flash(:info, "Position gelöscht.")
     |> load_data()}
  end

  ## Prices + chart

  def handle_event("refresh_prices", _params, socket) do
    %{updated: updated, errors: errors} = Depots.refresh_prices(socket.assigns.current_scope)

    socket =
      socket
      |> put_flash(:info, refresh_message(updated, errors))
      |> load_data()

    {:noreply, socket}
  end

  def handle_event("refresh_fx", _params, socket) do
    %{updated: updated, errors: errors} = Depots.refresh_fx_rates(socket.assigns.current_scope)

    socket =
      socket
      |> put_flash(:info, fx_refresh_message(updated, errors))
      |> load_data()

    {:noreply, socket}
  end

  def handle_event("portfolio_range", %{"days" => days}, socket) do
    today = Date.utc_today()

    {:noreply,
     socket
     |> assign(:portfolio_days, String.to_integer(days))
     |> assign(:portfolio_from, Date.add(today, -String.to_integer(days)))
     |> assign(:portfolio_to, today)
     |> load_data()}
  end

  ## Broker sync (depots only; accounts are synced on /accounts)

  def handle_event("broker_sync_start", %{"provider" => provider}, socket) do
    {:noreply, assign(socket, :broker_sync, broker_provider(provider))}
  end

  ## FinTS depot sync (HKWPD)

  def handle_event("fints_depot_sync", %{"profile" => profile}, socket) do
    if socket.assigns.fints_syncing do
      {:noreply, put_flash(socket, :error, "Es läuft bereits ein FinTS-Depotabruf.")}
    else
      start_fints_depot_sync(socket, profile)
    end
  end

  def handle_event("submit-tan", %{"tan" => secret}, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:tan_response, secret})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  def handle_event("cancel-tan", _params, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:tan_response, {:error, :user_cancelled}})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  @impl true
  def handle_info({FinanceWeb.BrokerSyncComponent, :done}, socket) do
    {:noreply, socket |> assign(:broker_sync, nil) |> load_data()}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, {:flash, kind, message}}, socket) do
    {:noreply, put_flash(socket, kind, message)}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, :closed}, socket) do
    {:noreply, assign(socket, :broker_sync, nil)}
  end

  @impl true
  def handle_info({:tan_challenge, task_pid, challenge}, socket) do
    {:noreply, assign(socket, tan: challenge, tan_task: task_pid, fints_syncing: true)}
  end

  def handle_info({:fints_depots_result, _task_pid, result}, socket) do
    socket = assign(socket, tan: nil, tan_task: nil, fints_syncing: false)

    case result do
      {:ok, summary} ->
        {:noreply, socket |> put_flash(:info, depot_summary(summary)) |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, fints_depot_error(reason))}
    end
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # session data and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    if socket.assigns.fints_syncing do
      {:noreply,
       socket
       |> assign(tan: nil, tan_task: nil, fints_syncing: false)
       |> put_flash(:error, "Der FinTS-Depotabruf wurde abgebrochen.")}
    else
      {:noreply, socket}
    end
  end

  defp start_fints_depot_sync(socket, profile) do
    scope = socket.assigns.current_scope
    live_view = self()

    case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
           on_challenge = fn challenge ->
             send(live_view, {:tan_challenge, self(), challenge})

             receive do
               {:tan_response, secret} when is_binary(secret) -> secret
               {:tan_response, {:error, reason}} -> {:error, reason}
             after
               300_000 -> {:error, :tan_timeout}
             end
           end

           result =
             Finance.Banking.FinTSClient.sync_depots(scope, profile, on_challenge: on_challenge)

           send(live_view, {:fints_depots_result, self(), result})
         end) do
      {:ok, pid} ->
        Process.monitor(pid)
        {:noreply, assign(socket, fints_syncing: true, tan: nil, tan_task: nil)}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "FinTS-Prozess konnte nicht gestartet werden: #{inspect(reason)}"
         )}
    end
  end

  defp depot_summary(summary) do
    "#{summary.positions} #{ngettext("Position", "Positionen", summary.positions)} " <>
      "aus #{summary.depots} #{ngettext("Depot", "Depots", summary.depots)} übernommen."
  end

  defp fints_depot_error(:not_supported),
    do: "Diese Bank bietet den Depotabruf über FinTS nicht an (HKWPD)."

  defp fints_depot_error(:no_depots),
    do: "Keine Depotkonten in den FinTS-Parametern gefunden."

  defp fints_depot_error(:missing_state),
    do: "Für diese FinTS-Verbindung fehlt der gespeicherte Zustand. Bitte neu einrichten."

  defp fints_depot_error(:unknown_profile), do: "FinTS-Profil nicht gefunden."
  defp fints_depot_error(:pin_required), do: "Für den Depotabruf wird die FinTS-PIN benötigt."
  defp fints_depot_error(:timeout), do: "Zeitüberschreitung beim FinTS-Depotabruf."

  defp fints_depot_error({:tan_required, _challenge}),
    do: "Die Bank verlangt eine Freigabe. Bitte den Abruf erneut starten."

  defp fints_depot_error(reason), do: "FinTS-Depotabruf fehlgeschlagen: #{inspect(reason)}"

  defp decoupled_tan?(tan) do
    tan["zka_tan_name"] == "Decoupled" or
      String.contains?(to_string(tan["method_name"]), "App") or
      String.contains?(to_string(tan["text"]), "App")
  end

  defp challenge_text(nil), do: nil

  defp challenge_text(text) when is_binary(text) do
    text
    |> String.split("<html>")
    |> hd()
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp broker_provider("comdirect"), do: :comdirect
  defp broker_provider("trade_republic"), do: :trade_republic

  defp refresh_message(updated, []),
    do: "#{updated} #{ngettext("Kurs", "Kurse", updated)} aktualisiert."

  defp refresh_message(updated, errors) do
    failed = Enum.map_join(errors, ", ", fn {name, _reason} -> name end)
    "#{updated} #{ngettext("Kurs", "Kurse", updated)} aktualisiert. Fehlgeschlagen: #{failed}."
  end

  defp fx_refresh_message(updated, []),
    do: "Wechselkurse aktualisiert (#{updated} #{ngettext("Position", "Positionen", updated)})."

  defp fx_refresh_message(updated, errors) do
    failed = Enum.map_join(errors, ", ", fn {currency, _reason} -> currency end)

    "Wechselkurse aktualisiert (#{updated} #{ngettext("Position", "Positionen", updated)}). " <>
      "Kein Kurs für: #{failed}."
  end

  defp load_data(socket) do
    scope = socket.assigns.current_scope
    Depots.record_all_snapshots(scope)
    allocation = Depots.allocation(scope)

    history =
      Depots.portfolio_history(scope, socket.assigns.portfolio_from, socket.assigns.portfolio_to)

    socket
    |> assign(:depots, Depots.list_depots(scope))
    |> assign(:fints_connections, fints_connections(scope))
    |> assign(:portfolio_total, Depots.portfolio_total(scope))
    |> assign(:fx_status, Depots.fx_status(scope))
    |> assign(:allocation, allocation_ring(allocation))
    |> assign(:has_allocation?, allocation != [])
    |> assign(:portfolio_history, history)
    |> assign(:portfolio_chart, portfolio_chart(history))
    |> assign(:has_portfolio?, history.series != [])
  end

  defp fints_connections(scope) do
    scope
    |> Banking.list_connections()
    |> Enum.filter(fn connection ->
      connection.provider == "fints" and connection.status == "active" and
        is_binary((connection.metadata || %{})["profile"]) and
        hkwpd_enabled?(connection.id)
    end)
  end

  # Only show the button when the stored BPD explicitly enables HKWPD. comdirect
  # advertises HIWPDS but sets HKWPD:N, so its depot sync stays in the REST flow.
  defp hkwpd_enabled?(connection_id) do
    case Finance.Repo.get_by(Finance.Banking.FinTSState, bank_connection_id: connection_id) do
      nil ->
        false

      state ->
        jobs = (state.bpd || %{})["jobs"] || %{}
        Map.get(jobs, "HKWPD") == true or Map.get(jobs, :HKWPD) == true
    end
  end

  # After a refresh/CRUD the chart div already exists (phx-update="ignore"), so
  # it won't re-mount and re-announce. Push the fresh spec directly when connected.

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Depots
        <:subtitle>Wertpapierdepots und Positionen — Kurse holst du über „Aktualisieren“</:subtitle>
        <:actions>
          <div class="flex flex-wrap items-center gap-2">
            <.link
              navigate={~p"/depots/steuern"}
              id="depot-tax-link"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
            >
              <.icon name="hero-receipt-percent-mini" class="size-4 align-text-bottom" /> Steuern
            </.link>
            <.print_button />
            <details
              id="depot-refresh-menu"
              class="group relative"
              phx-click-away={JS.remove_attribute("open", to: "#depot-refresh-menu")}
            >
              <summary class="cursor-pointer list-none rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200">
                <.icon name="hero-arrow-path-mini" class="size-4 align-text-bottom" /> Aktualisieren
                <.icon name="hero-chevron-down-mini" class="size-4 align-text-bottom opacity-60" />
              </summary>
              <div class="absolute right-0 z-20 mt-1 w-56 overflow-hidden rounded-md border border-base-300 bg-base-100 py-1 shadow-lg">
                <button
                  type="button"
                  id="refresh-prices-button"
                  phx-click="refresh_prices"
                  class="block w-full px-3 py-1.5 text-left text-sm transition-colors hover:bg-base-200"
                >
                  <.icon name="hero-arrow-path-mini" class="size-4 align-text-bottom" />
                  Kurse aktualisieren
                </button>
                <button
                  type="button"
                  id="refresh-fx-button"
                  phx-click="refresh_fx"
                  class="block w-full px-3 py-1.5 text-left text-sm transition-colors hover:bg-base-200"
                >
                  <.icon name="hero-arrows-right-left-mini" class="size-4 align-text-bottom" />
                  Wechselkurse aktualisieren
                </button>
              </div>
            </details>
            <details
              id="depot-sync-menu"
              class="group relative"
              phx-click-away={JS.remove_attribute("open", to: "#depot-sync-menu")}
            >
              <summary class="cursor-pointer list-none rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200">
                <.icon name="hero-building-library-mini" class="size-4 align-text-bottom" />
                Synchronisieren
                <.icon name="hero-chevron-down-mini" class="size-4 align-text-bottom opacity-60" />
              </summary>
              <div class="absolute left-0 z-20 mt-1 w-56 overflow-hidden rounded-md border border-base-300 bg-base-100 py-1 shadow-lg sm:left-auto sm:right-0">
                <button
                  :for={connection <- @fints_connections}
                  type="button"
                  id={"fints-depot-sync-#{connection.id}"}
                  phx-click="fints_depot_sync"
                  phx-value-profile={connection.metadata["profile"]}
                  disabled={@fints_syncing}
                  class="block w-full px-3 py-1.5 text-left text-sm transition-colors hover:bg-base-200 disabled:opacity-50"
                >
                  FinTS · {connection.aspsp_name}
                </button>
                <button
                  type="button"
                  id="comdirect-sync-button"
                  phx-click="broker_sync_start"
                  phx-value-provider="comdirect"
                  class="block w-full px-3 py-1.5 text-left text-sm transition-colors hover:bg-base-200"
                >
                  Comdirect
                </button>
                <button
                  type="button"
                  id="trade-republic-sync-button"
                  phx-click="broker_sync_start"
                  phx-value-provider="trade_republic"
                  class="block w-full px-3 py-1.5 text-left text-sm transition-colors hover:bg-base-200"
                >
                  Trade Republic
                </button>
              </div>
            </details>
            <details
              id="depot-export-menu"
              class="group relative"
              phx-click-away={JS.remove_attribute("open", to: "#depot-export-menu")}
            >
              <summary class="cursor-pointer list-none rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200">
                <.icon name="hero-arrow-down-tray-mini" class="size-4 align-text-bottom" /> Export
              </summary>
              <div class="absolute right-0 z-20 mt-1 w-40 overflow-hidden rounded-md border border-base-300 bg-base-100 py-1 shadow-lg">
                <.link
                  id="depot-export-csv"
                  href={~p"/depots/export/csv"}
                  class="block px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
                >
                  CSV
                </.link>
                <.link
                  id="depot-export-xlsx"
                  href={~p"/depots/export/xlsx"}
                  class="block px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
                >
                  Excel (.xlsx)
                </.link>
              </div>
            </details>
            <button
              type="button"
              id="new-depot-button"
              phx-click="new_depot"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              + Depot
            </button>
          </div>
        </:actions>
      </.header>

      <div class="flex flex-wrap items-end justify-between gap-4 px-1 pb-2">
        <div>
          <p class="text-xs font-medium text-muted">Gesamtwert</p>
          <p class="mt-1 text-4xl font-semibold tracking-tight tabular-nums text-strong sm:text-5xl">
            {Format.amount(@portfolio_total)}
          </p>
        </div>
        <div class="text-xs">
          <p :if={@fx_status.rates != %{}} id="fx-rates" class="text-base-content/60">
            <.icon name="hero-arrows-right-left-mini" class="size-4 align-text-bottom" />
            Umgerechnet mit {fx_rate_list(@fx_status.rates)}
          </p>
          <p :if={@fx_status.unconverted != []} id="fx-unconverted" class="text-warning">
            <.icon name="hero-exclamation-triangle-mini" class="size-4 align-text-bottom" />
            Kein Wechselkurs für {Enum.join(@fx_status.unconverted, ", ")} — diese Positionen fehlen
            in der Summe. Auf „Wechselkurse aktualisieren“ klicken.
          </p>
        </div>
      </div>

      <.live_component
        :if={@broker_sync}
        module={FinanceWeb.BrokerSyncComponent}
        id={"broker-sync-#{@broker_sync}"}
        provider={@broker_sync}
        part={:depots}
        current_scope={@current_scope}
      />

      <%!-- Depot form --%>
      <div
        :if={@depot_editing != nil}
        id="depot-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @depot_editing == :new, do: "Neues Depot", else: "Depot bearbeiten"}
        </h2>
        <.form
          for={@depot_form}
          id="depot-form-element"
          phx-change="validate_depot"
          phx-submit="save_depot"
          class="space-y-3"
        >
          <div>
            <label class="text-xs text-base-content/70">Name</label>
            <input
              type="text"
              name={@depot_form[:name].name}
              value={Phoenix.HTML.Form.normalize_value("text", @depot_form[:name].value)}
              required
              placeholder="z.B. Comdirect Depot"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
            <p
              :for={msg <- Enum.map(@depot_form[:name].errors, &translate_error/1)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
          </div>
          <div>
            <label class="text-xs text-base-content/70">
              Bank / Broker <span class="text-base-content/40">— optional</span>
            </label>
            <input
              type="text"
              name={@depot_form[:bank].name}
              value={Phoenix.HTML.Form.normalize_value("text", @depot_form[:bank].value)}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
          <div class="flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              phx-click="cancel_depot"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <%!-- Holding form --%>
      <div
        :if={@holding_editing != nil}
        id="holding-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @holding_editing == :new, do: "Neue Position", else: "Position bearbeiten"}
          <span :if={@holding_depot} class="text-base-content/50">— {@holding_depot.name}</span>
        </h2>
        <.form
          for={@holding_form}
          id="holding-form-element"
          phx-change="validate_holding"
          phx-submit="save_holding"
          class="space-y-3"
        >
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
              <input
                type="text"
                name={@holding_form[:name].name}
                value={Phoenix.HTML.Form.normalize_value("text", @holding_form[:name].value)}
                required
                placeholder="z.B. SAP SE"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
              <p
                :for={msg <- Enum.map(@holding_form[:name].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">Typ</label>
              <select
                name={@holding_form[:type].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option
                  :for={t <- Holding.types()}
                  value={t}
                  selected={t == to_string(@holding_form[:type].value)}
                >
                  {t}
                </option>
              </select>
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div>
              <label class="text-xs text-base-content/70">
                Symbol <span class="text-base-content/40">— Ticker für Kursabruf, z.B. SAP.DE</span>
              </label>
              <input
                type="text"
                name={@holding_form[:symbol].name}
                value={Phoenix.HTML.Form.normalize_value("text", @holding_form[:symbol].value)}
                placeholder="SAP.DE"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-mono"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                ISIN <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@holding_form[:isin].name}
                value={Phoenix.HTML.Form.normalize_value("text", @holding_form[:isin].value)}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-mono"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">Währung</label>
              <input
                type="text"
                name={@holding_form[:currency].name}
                value={
                  Phoenix.HTML.Form.normalize_value("text", @holding_form[:currency].value) || "EUR"
                }
                placeholder="EUR"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div>
              <label class="text-xs text-base-content/70">
                WKN <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@holding_form[:wkn].name}
                value={Phoenix.HTML.Form.normalize_value("text", @holding_form[:wkn].value)}
                placeholder="716460"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-mono uppercase"
              />
              <p
                :for={msg <- Enum.map(@holding_form[:wkn].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Markt <span class="text-base-content/40">— Handelsplatz, optional</span>
              </label>
              <input
                type="text"
                name={@holding_form[:market].name}
                value={Phoenix.HTML.Form.normalize_value("text", @holding_form[:market].value)}
                placeholder="XETRA"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Nominal <span class="text-base-content/40">— z. B. bei Anleihen</span>
              </label>
              <input
                type="number"
                step="0.01"
                min="0"
                name={@holding_form[:nominal].name}
                value={Phoenix.HTML.Form.normalize_value("number", @holding_form[:nominal].value)}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
              <p
                :for={msg <- Enum.map(@holding_form[:nominal].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div>
              <label class="text-xs text-base-content/70">Stückzahl</label>
              <input
                type="number"
                step="0.000001"
                min="0"
                name={@holding_form[:quantity].name}
                value={Phoenix.HTML.Form.normalize_value("number", @holding_form[:quantity].value)}
                required
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
              <p
                :for={msg <- Enum.map(@holding_form[:quantity].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Einstandskurs <span class="text-base-content/40">— je Stück, optional</span>
              </label>
              <input
                type="number"
                step="0.0001"
                min="0"
                name={@holding_form[:purchase_price].name}
                value={
                  Phoenix.HTML.Form.normalize_value("number", @holding_form[:purchase_price].value)
                }
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Kaufdatum <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="date"
                name={@holding_form[:purchase_date].name}
                value={Phoenix.HTML.Form.normalize_value("date", @holding_form[:purchase_date].value)}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
            </div>
          </div>

          <div class="flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              phx-click="cancel_holding"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <%!-- Portfolio value curve --%>
      <section :if={@depots != []} id="portfolio" class="surface-panel p-6">
        <div class="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 class="text-[15px] font-semibold tracking-tight text-strong">Wertentwicklung</h2>
            <p class="mt-0.5 text-xs text-muted">
              Täglicher Depotwert in EUR, erfasst beim Öffnen und bei Kurs-/FX-Aktualisierungen.
            </p>
          </div>
          <div class="inline-flex rounded-[10px] bg-[var(--bg-soft)] p-0.5 text-xs">
            <button
              :for={{days, label} <- [{30, "30 Tage"}, {90, "90 Tage"}, {365, "12 Monate"}]}
              type="button"
              phx-click="portfolio_range"
              phx-value-days={days}
              aria-pressed={to_string(@portfolio_days == days)}
              class={[
                "rounded-lg px-3 py-1 transition",
                if(@portfolio_days == days,
                  do: "bg-[var(--bg-elevated)] font-medium text-strong shadow-sm",
                  else: "text-muted hover:text-strong"
                )
              ]}
            >
              {label}
            </button>
          </div>
        </div>

        <p class="mt-4 text-[13px] text-muted">
          Aktuell
          <span class="text-2xl font-semibold tracking-tight tabular-nums text-strong">
            {Format.amount(@portfolio_history.latest_total)}
          </span>
          <span class={["ml-2 font-medium tabular-nums", change_class(@portfolio_history.change)]}>
            {Format.signed_amount(@portfolio_history.change)} · {format_pct(
              @portfolio_history.change_pct
            )}
          </span>
        </p>

        <p :if={!@has_portfolio?} class="py-10 text-center text-[13px] text-muted">
          Noch keine Wertentwicklung. Öffne die Seite oder aktualisiere die Kurse, um den ersten Punkt zu setzen.
        </p>

        <div :if={@has_portfolio?} class="mt-4 flex gap-3">
          <div class="relative w-24 shrink-0 text-right text-[11px] tabular-nums text-muted">
            <span
              :for={tick <- @portfolio_chart.ticks}
              class="absolute right-0 -translate-y-1/2 whitespace-nowrap"
              style={"top: #{tick.y / @portfolio_chart.height * 100}%"}
            >
              {Format.amount(tick.label)}
            </span>
          </div>
          <div class="min-w-0 flex-1">
            <svg
              id="portfolio-chart"
              viewBox={"0 0 #{@portfolio_chart.width} #{@portfolio_chart.height}"}
              preserveAspectRatio="none"
              class="h-56 w-full overflow-visible"
              role="img"
              aria-label="Depotwert im Zeitverlauf"
            >
              <defs>
                <linearGradient id="portfolio-fill" x1="0" y1="0" x2="0" y2="1">
                  <stop offset="0" stop-color="var(--accent)" stop-opacity="0.16" />
                  <stop offset="1" stop-color="var(--accent)" stop-opacity="0" />
                </linearGradient>
              </defs>
              <line
                :for={tick <- @portfolio_chart.ticks}
                x1="0"
                x2={@portfolio_chart.width}
                y1={tick.y}
                y2={tick.y}
                stroke="var(--border-faint)"
                vector-effect="non-scaling-stroke"
              />
              <path :if={@portfolio_chart.area} d={@portfolio_chart.area} fill="url(#portfolio-fill)" />
              <path
                :for={depot <- @portfolio_chart.depots}
                data-depot={depot.name}
                d={depot.path}
                fill="none"
                stroke={depot.color}
                stroke-width="1.5"
                vector-effect="non-scaling-stroke"
              />
              <path
                data-depot="Gesamt"
                d={@portfolio_chart.total}
                fill="none"
                stroke="var(--accent)"
                stroke-width="2.5"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <div class="mt-2 flex justify-between text-[11px] text-muted">
              <span>{format_date(@portfolio_chart.from)}</span>
              <span>{format_date(@portfolio_chart.to)}</span>
            </div>
          </div>
        </div>

        <div
          :if={@has_portfolio? and @portfolio_chart.depots != []}
          class="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted"
        >
          <span class="inline-flex items-center gap-1.5">
            <span class="h-0.5 w-4 rounded bg-[var(--accent)]" /> Gesamt
          </span>
          <span :for={depot <- @portfolio_chart.depots} class="inline-flex items-center gap-1.5">
            <span class="h-0.5 w-4 rounded" style={"background: #{depot.color}"} />
            {depot.name}
          </span>
        </div>
      </section>

      <%!-- Allocation by asset class --%>
      <section :if={@has_allocation?} id="allocation" class="surface-panel p-6">
        <h2 class="text-[15px] font-semibold tracking-tight text-strong">Anlageklassen</h2>
        <div class="mt-4 flex flex-col items-center gap-8 sm:flex-row">
          <div class="relative size-48 shrink-0">
            <svg
              id="allocation-chart"
              viewBox="0 0 200 200"
              class="size-full -rotate-90"
              role="img"
              aria-label="Depotwert nach Anlageklasse"
            >
              <circle
                :for={segment <- @allocation.segments}
                data-label={segment.label}
                cx="100"
                cy="100"
                r={@allocation.radius}
                fill="none"
                stroke={segment.color}
                stroke-width="16"
                stroke-dasharray={segment.dash}
                stroke-dashoffset={segment.offset}
              />
            </svg>
            <div class="absolute inset-0 grid place-content-center text-center">
              <span class="text-xs text-muted">Gesamt</span>
              <span class="text-lg font-semibold tracking-tight tabular-nums text-strong">
                {Format.amount(Decimal.from_float(@allocation.total * 1.0))}
              </span>
            </div>
          </div>
          <ul class="w-full min-w-0 flex-1 divide-y divide-[var(--border-faint)] text-[13px]">
            <li :for={segment <- @allocation.segments} class="flex items-center gap-3 py-2">
              <span class="size-2 shrink-0 rounded-full" style={"background: #{segment.color}"} />
              <span class="min-w-0 flex-1 truncate text-strong">{segment.label}</span>
              <span class="w-12 text-right text-xs tabular-nums text-muted">{segment.share} %</span>
              <span class="w-32 text-right font-medium tabular-nums text-strong">
                {Format.amount(Decimal.from_float(segment.value * 1.0))}
              </span>
            </li>
          </ul>
        </div>
      </section>

      <%!-- Depot cards --%>
      <div
        :if={@depots == []}
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Depots angelegt. „+ Depot" oben startet das erste.
      </div>

      <div class="space-y-6">
        <div
          :for={depot <- @depots}
          id={"depot-card-#{depot.id}"}
          class="rounded-lg border border-base-300 bg-base-100 overflow-hidden"
        >
          <div class="flex flex-col gap-2 border-b border-base-300 bg-base-200/40 px-4 py-2 sm:flex-row sm:items-center sm:justify-between">
            <div class="min-w-0">
              <span class="font-medium">{depot.name}</span>
              <span :if={not blank?(depot.bank)} class="ml-2 text-xs text-base-content/50">
                {depot.bank}
              </span>
            </div>
            <div class="flex flex-wrap items-center gap-2 sm:gap-3">
              <span class="font-mono text-sm tabular-nums">{Format.amount(depot.total)}</span>
              <button
                type="button"
                phx-click="new_holding"
                phx-value-depot_id={depot.id}
                class="rounded-md border border-primary/40 px-2 py-1 text-xs text-primary hover:bg-primary/10"
              >
                + Position
              </button>
              <button
                type="button"
                phx-click="edit_depot"
                phx-value-id={depot.id}
                class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
              >
                Bearbeiten
              </button>
              <button
                type="button"
                phx-click="delete_depot"
                phx-value-id={depot.id}
                data-confirm={"Depot „#{depot.name}“ und alle Positionen löschen?"}
                class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
              >
                Löschen
              </button>
            </div>
          </div>

          <table class="responsive-table w-full text-sm">
            <thead class="text-base-content/70">
              <tr>
                <th class="px-4 py-2 text-left font-medium">Position</th>
                <th class="px-4 py-2 text-left font-medium w-20">Typ</th>
                <th class="px-4 py-2 text-right font-medium w-28">Stück</th>
                <th class="px-4 py-2 text-right font-medium w-40">Kurs</th>
                <th class="px-4 py-2 text-right font-medium w-32">Wert</th>
                <th class="px-4 py-2 text-right font-medium w-32">Gewinn</th>
                <th class="px-4 py-2 text-right font-medium w-28">Aktionen</th>
              </tr>
            </thead>
            <tbody>
              <tr :if={depot.holdings == []}>
                <td colspan="7" class="px-4 py-6 text-center text-base-content/50">
                  Keine Positionen. „+ Position" fügt die erste hinzu.
                </td>
              </tr>
              <tr
                :for={h <- depot.holdings}
                id={"holding-row-#{h.id}"}
                class="border-t border-base-300"
              >
                <td class="responsive-table-title px-4 py-2">
                  <span class="font-medium">{h.name}</span>
                  <span :if={not blank?(h.symbol)} class="ml-1 font-mono text-xs text-base-content/40">
                    {h.symbol}
                  </span>
                  <span
                    :if={holding_codes(h) != ""}
                    class="block font-mono text-xs text-base-content/40"
                  >
                    {holding_codes(h)}
                  </span>
                </td>
                <td class="px-4 py-2 text-base-content/70" data-label="Typ">{h.type}</td>
                <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Stück">
                  {format_quantity(h.quantity)}
                  <span :if={h.nominal} class="block font-sans text-xs text-base-content/40">
                    Nominal {Format.amount(h.nominal)}
                  </span>
                </td>
                <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Kurs">
                  {money(h.current_price, h.currency)}
                  <span :if={h.price_updated_at} class="block text-xs font-sans text-base-content/40">
                    {format_dt(h.price_updated_at)}
                  </span>
                </td>
                <td class="px-4 py-2 text-right font-mono tabular-nums font-medium" data-label="Wert">
                  {money(Holding.current_value(h), h.currency)}
                </td>
                <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Gewinn">
                  <span class={profit_class(h)}>{money(Holding.profit(h), h.currency)}</span>
                  <span
                    :if={not is_nil(Holding.profit(h))}
                    class={["block text-xs", profit_class(h)]}
                  >
                    {format_profit_pct(h)}
                  </span>
                  <span :if={h.purchase_date} class="block font-sans text-xs text-base-content/40">
                    seit {format_date(h.purchase_date)}
                  </span>
                </td>
                <td class="px-4 py-2 text-right whitespace-nowrap" data-label="Aktionen">
                  <button
                    type="button"
                    phx-click="edit_holding"
                    phx-value-id={h.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Bearbeiten
                  </button>
                  <button
                    type="button"
                    phx-click="delete_holding"
                    phx-value-id={h.id}
                    data-confirm={"Position „#{h.name}“ löschen?"}
                    class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                  >
                    Löschen
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <div
        :if={@tan}
        id="fints-depot-tan-dialog"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4"
      >
        <div class="w-full max-w-md rounded-lg border border-base-300 bg-base-100 p-5 shadow-xl">
          <h2 class="text-sm font-medium">
            {if @tan["type"] == "password", do: "PIN erforderlich", else: "Freigabe erforderlich"}
          </h2>
          <p :if={@tan["title"]} class="mt-1 text-xs text-base-content/60">{@tan["title"]}</p>
          <p :if={@tan["text"]} class="mt-2 text-sm">{challenge_text(@tan["text"])}</p>

          <img
            :if={@tan["image_base64"]}
            src={"data:#{@tan["mime_type"] || "image/png"};base64,#{@tan["image_base64"]}"}
            alt="TAN-Challenge"
            class="mx-auto my-3 max-h-64"
          />

          <p :if={@tan["challenge"]} class="my-2 break-all font-mono text-sm tracking-widest">
            {@tan["challenge"]}
          </p>

          <form id="fints-depot-tan-form" phx-submit="submit-tan" class="mt-4 space-y-3">
            <label class="block text-xs text-base-content/60" for="fints-depot-tan-secret">
              {if @tan["type"] == "password", do: "PIN", else: "TAN"}
            </label>
            <input
              id="fints-depot-tan-secret"
              name="tan"
              type="password"
              autocomplete="one-time-code"
              required={@tan["type"] == "password" or not decoupled_tan?(@tan)}
              class={input_class()}
              autofocus
            />
            <p :if={@tan["type"] == "password"} class="text-xs text-base-content/60">
              Die PIN wird nur an die Bank übergeben und nicht gespeichert.
            </p>
            <p :if={decoupled_tan?(@tan)} class="text-xs text-base-content/60">
              Bestätige die Freigabe in der Banking-App und klicke hier auf „Bestätigen“.
              Das Feld kann leer bleiben.
            </p>
            <p
              :if={@tan["type"] != "password" and not decoupled_tan?(@tan)}
              class="text-xs text-base-content/60"
            >
              Gib die angezeigte TAN ein.
            </p>
            <div class="flex gap-2">
              <button
                type="submit"
                class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content"
              >
                Bestätigen
              </button>
              <button
                type="button"
                phx-click="cancel-tan"
                class="rounded-md px-3 py-1.5 text-sm text-base-content/70 hover:bg-base-200"
              >
                Abbrechen
              </button>
            </div>
          </form>
        </div>
      </div>
    </Layouts.app>
    """
  end

  # "USD 0,9000 · GBP 1,2000" — enough to reconcile the total against the bank
  # by hand. Four decimals: fewer would round a large position visibly off.
  defp fx_rate_list(rates) do
    rates
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map_join(" · ", fn {currency, rate} ->
      formatted =
        rate |> Decimal.round(4) |> Decimal.to_string(:normal) |> String.replace(".", ",")

      "#{currency} #{formatted}"
    end)
  end

  defp money(nil, _currency), do: "—"
  defp money(%Decimal{} = d, "EUR"), do: Format.amount(d)

  defp money(%Decimal{} = d, currency) do
    (d |> Decimal.round(2) |> Decimal.to_string(:normal)) <> " " <> currency
  end

  defp format_quantity(%Decimal{} = q), do: q |> Decimal.normalize() |> Decimal.to_string(:normal)
  defp format_quantity(_), do: "0"

  defp format_dt(%DateTime{} = dt), do: Calendar.strftime(dt, "%d.%m.%Y %H:%M")

  @chart_width 800
  @chart_height 220
  @palette ~w(#0a84ff #30d158 #ff9f0a #ff375f #bf5af2 #64d2ff #ffd60a #ac8e68)
  @ring_radius 88

  # Allocation ring: one stroke-dash segment per asset class on one circle.
  defp allocation_ring(rows) do
    total = rows |> Enum.map(& &1.value) |> Enum.sum()
    circumference = 2 * :math.pi() * @ring_radius
    gap = if length(rows) > 1, do: 3.0, else: 0.0

    {segments, _offset} =
      rows
      |> Enum.zip(Stream.cycle(@palette))
      |> Enum.map_reduce(0.0, fn {row, color}, offset ->
        share = if total > 0, do: row.value / total, else: 0.0
        length = share * circumference

        segment = %{
          label: row.label,
          value: row.value,
          share: round(share * 100),
          color: color,
          dash: "#{round1(max(length - gap, 0.5))} #{round1(circumference)}",
          offset: round1(-offset)
        }

        {segment, offset + length}
      end)

    %{segments: segments, total: total, radius: @ring_radius}
  end

  # Portfolio value per day: the total as a bold line with area, single
  # depots as thin lines — only when there is more than one depot, otherwise
  # they would repeat the total.
  defp portfolio_chart(%{series: []}), do: nil

  defp portfolio_chart(history) do
    by_depot = Enum.group_by(history.series, & &1["depot"])
    {total, depots} = Map.pop(by_depot, "Gesamt", [])
    depots = if map_size(depots) > 1, do: depots, else: %{}

    values = Enum.map(history.series, & &1["value"])
    {min, max} = Enum.min_max(values)
    {min, max} = if min == max, do: {min - 1, max + 1}, else: {min, max}
    days = max(Date.diff(history.to, history.from), 1)

    x = fn iso ->
      round1(Date.diff(Date.from_iso8601!(iso), history.from) / days * @chart_width)
    end

    y = fn value -> round1(8 + (@chart_height - 16) * (1 - (value - min) / (max - min))) end

    path = fn points ->
      points
      |> Enum.sort_by(& &1["date"])
      |> Enum.with_index()
      |> Enum.map_join(" ", fn
        {point, 0} -> "M#{x.(point["date"])},#{y.(point["value"])}"
        {point, _} -> "L#{x.(point["date"])},#{y.(point["value"])}"
      end)
    end

    total_path = path.(total)

    %{
      width: @chart_width,
      height: @chart_height,
      total: total_path,
      area: total_area(total_path, total, x),
      depots:
        depots
        |> Enum.sort_by(fn {name, _} -> name end)
        |> Enum.zip(Stream.cycle(tl(@palette)))
        |> Enum.map(fn {{name, points}, color} ->
          %{name: name, color: color, path: path.(points)}
        end),
      ticks:
        for(value <- [max, (min + max) / 2, min], do: %{y: y.(value), label: round_euro(value)}),
      from: history.from,
      to: history.to
    }
  end

  defp total_area(_path, [], _x), do: nil

  defp total_area(path, points, x) do
    dates = points |> Enum.map(& &1["date"]) |> Enum.sort()
    "#{path} L#{x.(List.last(dates))},#{@chart_height} L#{x.(hd(dates))},#{@chart_height} Z"
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  defp round_euro(value), do: value |> Kernel.*(1.0) |> Decimal.from_float() |> Decimal.round(0)

  defp format_pct(nil), do: "—"

  defp format_pct(%Decimal{} = pct) do
    sign = if Decimal.negative?(pct), do: "", else: "+"
    value = pct |> Decimal.to_string(:normal) |> String.replace(".", ",")
    "#{sign}#{value} %"
  end

  defp format_profit_pct(holding) do
    case Holding.profit_pct(holding) do
      nil -> nil
      pct -> pct |> Decimal.round(1) |> format_pct()
    end
  end

  defp profit_class(holding) do
    case Holding.profit(holding) do
      nil -> "text-muted"
      %Decimal{} = profit -> change_class(profit)
    end
  end

  defp change_class(%Decimal{} = change) do
    cond do
      Decimal.positive?(change) -> "text-[var(--positive)]"
      Decimal.negative?(change) -> "text-[var(--negative)]"
      true -> "text-muted"
    end
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp holding_codes(holding) do
    [holding.wkn, holding.isin, holding.market]
    |> Enum.reject(&blank?/1)
    |> Enum.join(" · ")
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(s) when is_binary(s), do: String.trim(s) == ""
end
