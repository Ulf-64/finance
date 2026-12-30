defmodule FinanceWeb.ContractLive do
  @moduledoc """
  Curated contracts and their price development.

  Master-detail: the left column lists contracts with the trend the agent
  computed, the right column is the selected contract — its price history,
  its assigned bookings, and the two ways to assign more (counterparty
  suggestions, free-text search).
  """
  use FinanceWeb, :live_view

  alias Finance.Contract
  alias Finance.Contracts
  alias Finance.Contracts.Deadline
  alias Finance.Contracts.PriceHistory

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Contracts.subscribe(socket.assigns.current_scope)

    {:ok,
     socket
     |> assign(:selected, nil)
     |> assign(:history, nil)
     |> assign(:suggestions, [])
     |> assign(:search_term, "")
     |> assign(:search_results, [])
     |> assign(:form, nil)
     |> load_contracts()}
  end

  ## Contract CRUD

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply, assign(socket, :form, to_form(Contracts.change_contract(%Contract{})))}
  end

  def handle_event("cancel_form", _params, socket) do
    {:noreply, assign(socket, :form, nil)}
  end

  def handle_event("validate", %{"contract" => attrs}, socket) do
    changeset =
      %Contract{}
      |> Contracts.change_contract(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"contract" => attrs}, socket) do
    case Contracts.create_contract(socket.assigns.current_scope, attrs) do
      {:ok, contract} ->
        {:noreply,
         socket
         |> put_flash(:info, "Vertrag angelegt. Jetzt Buchungen zuordnen.")
         |> assign(:form, nil)
         |> load_contracts()
         |> select_contract(contract.id)}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("validate_terms", %{"terms" => attrs}, socket) do
    changeset =
      socket.assigns.selected
      |> Contracts.change_contract(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :terms_form, to_form(changeset, as: :terms))}
  end

  def handle_event("save_terms", %{"terms" => attrs}, socket) do
    scope = socket.assigns.current_scope

    case Contracts.update_contract(scope, socket.assigns.selected, attrs) do
      {:ok, contract} ->
        {:noreply,
         socket
         |> put_flash(:info, "Kündigungsfrist gespeichert.")
         |> load_contracts()
         |> refresh_selection(contract)}

      {:error, changeset} ->
        {:noreply, assign(socket, :terms_form, to_form(changeset, as: :terms))}
    end
  end

  def handle_event("select", %{"id" => id}, socket) do
    {:noreply, select_contract(socket, String.to_integer(id))}
  end

  def handle_event("close", _params, socket) do
    {:noreply, clear_selection(socket)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    contract = Contracts.get_contract!(scope, String.to_integer(id))
    {:ok, _} = Contracts.delete_contract(scope, contract)

    {:noreply,
     socket
     |> put_flash(:info, "Vertrag gelöscht. Die Buchungen selbst bleiben unverändert.")
     |> clear_selection()
     |> load_contracts()}
  end

  ## Assigning bookings

  def handle_event("search", %{"q" => term}, socket) do
    {:noreply,
     socket
     |> assign(:search_term, term)
     |> assign(
       :search_results,
       Contracts.search_assignable(socket.assigns.current_scope, socket.assigns.selected, term)
     )}
  end

  def handle_event("add_tx", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    {:ok, contract} =
      Contracts.add_transaction(scope, socket.assigns.selected, String.to_integer(id))

    {:noreply, socket |> load_contracts() |> refresh_selection(contract)}
  end

  def handle_event("remove_tx", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    {:ok, contract} =
      Contracts.remove_transaction(scope, socket.assigns.selected, String.to_integer(id))

    {:noreply, socket |> load_contracts() |> refresh_selection(contract)}
  end

  def handle_event("add_suggestions", _params, socket) do
    scope = socket.assigns.current_scope

    {:ok, contract, added} = Contracts.add_suggestions(scope, socket.assigns.selected)

    {:noreply,
     socket
     |> put_flash(:info, "#{added} #{ngettext("Buchung", "Buchungen", added)} zugeordnet.")
     |> load_contracts()
     |> refresh_selection(contract)}
  end

  def handle_event("analyze_all", _params, socket) do
    count = Contracts.queue_all(socket.assigns.current_scope)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "#{count} #{ngettext("Vertrag", "Verträge", count)} zur Prüfung vorgemerkt."
     )
     |> load_contracts()}
  end

  ## Agent results arriving

  @impl true
  def handle_info({event, id}, socket)
      when event in [:contract_analyzed, :contract_created, :contract_updated, :contract_deleted] do
    socket = load_contracts(socket)

    selected = socket.assigns.selected

    socket =
      cond do
        event == :contract_deleted ->
          socket

        selected == nil ->
          socket

        selected.id != id ->
          socket

        true ->
          refresh_selection(socket, Contracts.get_contract!(socket.assigns.current_scope, id))
      end

    {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  ## Assign helpers

  defp load_contracts(socket) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:contracts, Contracts.list_contracts(scope))
    |> assign(:pending_count, Contracts.count_pending(scope))
  end

  defp select_contract(socket, id) do
    refresh_selection(socket, Contracts.get_contract!(socket.assigns.current_scope, id))
  end

  defp refresh_selection(socket, %Contract{} = contract) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:selected, contract)
    |> assign(:terms_form, to_form(Contracts.change_contract(contract), as: :terms))
    |> assign(:deadline, Deadline.next(contract, Date.utc_today()))
    |> assign(:history, Contracts.price_history(contract))
    |> assign(:suggestions, Contracts.suggestions(scope, contract))
    |> assign(
      :search_results,
      Contracts.search_assignable(scope, contract, socket.assigns.search_term)
    )
  end

  defp clear_selection(socket) do
    socket
    |> assign(:selected, nil)
    |> assign(:history, nil)
    |> assign(:suggestions, [])
    |> assign(:search_term, "")
    |> assign(:search_results, [])
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Verträge
        <:subtitle>
          Buchungen zu einem Vertrag zusammenfassen und die Preisentwicklung verfolgen
        </:subtitle>
        <:actions>
          <button
            :if={@contracts != []}
            id="analyze-all"
            type="button"
            phx-click="analyze_all"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Alle neu prüfen
          </button>
          <button
            id="new-contract"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            + Vertrag
          </button>
        </:actions>
      </.header>

      <div
        :if={@pending_count > 0}
        id="pending-banner"
        class="mb-4 flex items-center gap-2 rounded-lg border border-base-300 bg-base-200/60 px-4 py-2 text-sm"
      >
        <.icon name="hero-arrow-path" class="size-4 animate-spin text-base-content/60" />
        {@pending_count} {ngettext("Vertrag wird", "Verträge werden", @pending_count)} vom Agenten geprüft…
      </div>

      <div
        :if={@form}
        id="contract-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">Neuer Vertrag</h2>

        <.form for={@form} id="new-contract-form" phx-change="validate" phx-submit="save">
          <label class="text-xs text-base-content/70">
            Name
            <span class="text-base-content/40">— z.B. „KFZ-Versicherung" oder „Mobilfunk Lena"</span>
          </label>
          <input
            type="text"
            name={@form[:name].name}
            value={Phoenix.HTML.Form.normalize_value("text", @form[:name].value)}
            required
            class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />
          <p
            :for={msg <- Enum.map(@form[:name].errors, &translate_error/1)}
            class="mt-1 text-xs text-error"
          >
            {msg}
          </p>

          <div class="mt-3 flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Anlegen
            </button>
            <button
              type="button"
              phx-click="cancel_form"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div class="grid gap-6 lg:grid-cols-[minmax(0,340px)_minmax(0,1fr)]">
        <%!-- Vertragsliste --%>
        <div id="contract-list" class="space-y-2">
          <p
            :if={@contracts == []}
            class="rounded-lg border border-dashed border-base-300 px-4 py-8 text-center text-sm text-base-content/60"
          >
            Noch keine Verträge. Lege einen an und ordne ihm Buchungen zu.
          </p>

          <button
            :for={c <- @contracts}
            id={"contract-#{c.id}"}
            type="button"
            phx-click="select"
            phx-value-id={c.id}
            class={[
              "w-full rounded-lg border px-4 py-3 text-left transition",
              if(@selected && @selected.id == c.id,
                do: "border-primary bg-primary/5",
                else: "border-base-300 bg-base-100 hover:bg-base-200/60"
              )
            ]}
          >
            <div class="flex items-start justify-between gap-2">
              <span class="text-sm font-medium">{c.name}</span>
              <span class={["shrink-0 rounded-full px-2 py-0.5 text-xs", trend_classes(c.trend)]}>
                {trend_label(c.trend)}
              </span>
            </div>

            <div class="mt-1 flex items-center gap-2 text-xs text-base-content/60">
              <span>{cadence_label(c.cadence)}</span>
              <span>·</span>
              <span>
                {c.occurrences || 0} {ngettext("Buchung", "Buchungen", c.occurrences || 0)}
              </span>
            </div>

            <div
              :if={deadline = Deadline.next(c, Date.utc_today())}
              id={"contract-#{c.id}-deadline"}
              class="mt-1 text-xs text-base-content/70"
            >
              Kündigen bis {format_date(deadline.deadline)}
            </div>

            <div :if={c.latest_amount} class="mt-1 flex items-center gap-2 text-xs">
              <span class="font-mono tabular-nums">{Format.amount(c.latest_amount)}</span>
              <span :if={c.latest_delta_pct} class={delta_text_class(c.latest_delta_pct)}>
                {format_pct(c.latest_delta_pct)}
              </span>
            </div>
          </button>
        </div>

        <%!-- Detail --%>
        <div
          :if={@selected == nil}
          class="rounded-lg border border-dashed border-base-300 px-4 py-12 text-center text-sm text-base-content/60"
        >
          Wähle einen Vertrag aus.
        </div>

        <div :if={@selected} id="contract-detail" class="space-y-6">
          <div class="rounded-lg border border-base-300 bg-base-100 p-4">
            <div class="flex items-start justify-between gap-3">
              <div>
                <h2 class="text-base font-semibold">{@selected.name}</h2>
                <p :if={@selected.counterparty} class="mt-0.5 font-mono text-xs text-base-content/60">
                  {@selected.counterparty}
                </p>
              </div>
              <div class="flex shrink-0 gap-2">
                <button
                  type="button"
                  phx-click="close"
                  class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                >
                  Schließen
                </button>
                <button
                  type="button"
                  phx-click="delete"
                  phx-value-id={@selected.id}
                  data-confirm={"Vertrag „#{@selected.name}\" löschen? Die Buchungen selbst bleiben unverändert."}
                  class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                >
                  Löschen
                </button>
              </div>
            </div>

            <div class="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
              <div>
                <div class="text-xs text-base-content/60">Rhythmus</div>
                <div class="text-sm font-medium">{cadence_label(@selected.cadence)}</div>
              </div>
              <div>
                <div class="text-xs text-base-content/60">Letzter Betrag</div>
                <div class="text-sm font-medium font-mono tabular-nums">
                  {Format.amount(@history.latest_amount)}
                </div>
              </div>
              <div>
                <div class="text-xs text-base-content/60">Zur Vorbuchung</div>
                <div class={["text-sm font-medium", delta_text_class(@history.latest_delta_pct)]}>
                  {format_pct(@history.latest_delta_pct)}
                </div>
              </div>
              <div>
                <div class="text-xs text-base-content/60">Seit Beginn</div>
                <div class={["text-sm font-medium", delta_text_class(@history.total_delta_pct)]}>
                  {format_pct(@history.total_delta_pct)}
                </div>
              </div>
            </div>

            <p
              :if={@history.trend == :rising}
              id="rising-hint"
              class="mt-4 rounded-md border border-warning/40 bg-warning/10 px-3 py-2 text-xs"
            >
              Der letzte Betrag liegt über {PriceHistory.stable_pct()} % über dem vorherigen — ein guter Moment,
              beim Anbieter nach einem besseren Tarif zu fragen.
            </p>

            <p
              :if={@history.trend == :unknown}
              class="mt-4 text-xs text-base-content/60"
            >
              Zu wenig Historie für eine Aussage — es braucht mindestens zwei zugeordnete Buchungen.
            </p>
          </div>

          <%!-- Kündigung --%>
          <div id="contract-terms" class="rounded-lg border border-base-300 bg-base-100 p-4">
            <div class="flex items-start justify-between gap-3">
              <h3 class="text-sm font-medium">Laufzeit und Kündigung</h3>
              <p :if={@deadline} id="contract-deadline" class="text-sm">
                Kündigen bis <span class="font-medium">{format_date(@deadline.deadline)}</span>
                <span class="text-base-content/60">
                  · Vertragsende {format_date(@deadline.ends_on)}
                </span>
              </p>
            </div>

            <.form
              for={@terms_form}
              id="contract-terms-form"
              phx-change="validate_terms"
              phx-submit="save_terms"
              class="mt-3 grid gap-x-3 sm:grid-cols-2"
            >
              <.input field={@terms_form[:ends_on]} type="date" label="Laufzeit bis" />
              <.input
                field={@terms_form[:notice_months]}
                type="number"
                min="0"
                label="Kündigungsfrist (Monate)"
              />
              <.input
                field={@terms_form[:notice_basis]}
                type="select"
                label="Kündbar zum"
                options={[{"Laufzeitende", "term_end"}, {"Monatsende", "month_end"}]}
              />
              <.input
                field={@terms_form[:renewal_months]}
                type="number"
                min="1"
                label="Verlängerung (Monate, leer = keine)"
              />
              <div class="sm:col-span-2">
                <button
                  type="submit"
                  id="save-contract-terms"
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
                >
                  Speichern
                </button>
              </div>
            </.form>
            <p class="mt-3 text-xs text-base-content/60">
              Bei „Monatsende" gilt „Laufzeit bis" als Mindestlaufzeit. Die Erinnerung kommt per
              <.link navigate={~p"/benachrichtigungen"} class="underline">Benachrichtigung</.link>
              – Frist ohne Gewähr, maßgeblich ist dein Vertrag.
            </p>
          </div>

          <%!-- Preisverlauf --%>
          <div class="rounded-lg border border-base-300 bg-base-100 overflow-hidden">
            <h3 class="border-b border-base-300 bg-base-200/60 px-4 py-2 text-sm font-medium">
              Preisverlauf
            </h3>
            <table class="w-full text-sm">
              <thead class="text-base-content/70">
                <tr>
                  <th class="px-4 py-2 text-left font-medium">Datum</th>
                  <th class="px-4 py-2 text-right font-medium">Betrag</th>
                  <th class="px-4 py-2 text-right font-medium">Veränderung</th>
                  <th class="px-4 py-2 text-right font-medium">%</th>
                </tr>
              </thead>
              <tbody>
                <tr :if={@history.steps == []}>
                  <td colspan="4" class="px-4 py-6 text-center text-base-content/60">
                    Noch keine Buchungen zugeordnet.
                  </td>
                </tr>
                <tr
                  :for={step <- @history.steps}
                  id={"step-#{step.date}-#{step.amount}"}
                  class="border-t border-base-300"
                >
                  <td class="px-4 py-2">{Calendar.strftime(step.date, "%d.%m.%Y")}</td>
                  <td class="px-4 py-2 text-right font-mono tabular-nums">
                    {Format.amount(step.amount)}
                  </td>
                  <td class={[
                    "px-4 py-2 text-right font-mono tabular-nums",
                    delta_text_class(step.delta_pct)
                  ]}>
                    {format_delta(step.delta)}
                  </td>
                  <td class={["px-4 py-2 text-right", delta_text_class(step.delta_pct)]}>
                    {format_pct(step.delta_pct)}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <%!-- Zugeordnete Buchungen --%>
          <div class="rounded-lg border border-base-300 bg-base-100 overflow-hidden">
            <h3 class="border-b border-base-300 bg-base-200/60 px-4 py-2 text-sm font-medium">
              Zugeordnete Buchungen
            </h3>
            <ul class="divide-y divide-base-300">
              <li
                :for={tx <- @selected.transactions}
                id={"member-#{tx.id}"}
                class="flex items-center justify-between gap-3 px-4 py-2 text-sm"
              >
                <div class="min-w-0">
                  <div class="truncate">{tx.payee || tx.payer || "—"}</div>
                  <div class="text-xs text-base-content/60">
                    {Calendar.strftime(tx.booking_date, "%d.%m.%Y")}
                  </div>
                </div>
                <div class="flex shrink-0 items-center gap-3">
                  <span class="font-mono tabular-nums">{Format.amount(tx.amount, tx.currency)}</span>
                  <button
                    type="button"
                    phx-click="remove_tx"
                    phx-value-id={tx.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Entfernen
                  </button>
                </div>
              </li>
            </ul>
          </div>

          <%!-- Vorschläge aus der Gegenpartei --%>
          <div
            :if={@suggestions != []}
            id="suggestions"
            class="rounded-lg border border-base-300 bg-base-100 overflow-hidden"
          >
            <div class="flex items-center justify-between gap-2 border-b border-base-300 bg-base-200/60 px-4 py-2">
              <h3 class="text-sm font-medium">
                Passende Buchungen von „{@selected.counterparty}"
              </h3>
              <button
                id="add-all-suggestions"
                type="button"
                phx-click="add_suggestions"
                class="rounded-md bg-primary px-2 py-1 text-xs font-medium text-primary-content hover:opacity-90"
              >
                Alle übernehmen
              </button>
            </div>
            <ul class="divide-y divide-base-300">
              <li
                :for={tx <- @suggestions}
                id={"suggestion-#{tx.id}"}
                class="flex items-center justify-between gap-3 px-4 py-2 text-sm"
              >
                <div class="min-w-0">
                  <div class="truncate">{tx.payee || tx.payer || "—"}</div>
                  <div class="text-xs text-base-content/60">
                    {Calendar.strftime(tx.booking_date, "%d.%m.%Y")}
                  </div>
                </div>
                <div class="flex shrink-0 items-center gap-3">
                  <span class="font-mono tabular-nums">{Format.amount(tx.amount, tx.currency)}</span>
                  <button
                    type="button"
                    phx-click="add_tx"
                    phx-value-id={tx.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Zuordnen
                  </button>
                </div>
              </li>
            </ul>
          </div>

          <%!-- Freie Suche --%>
          <div class="rounded-lg border border-base-300 bg-base-100 p-4">
            <h3 class="text-sm font-medium">Buchung suchen und zuordnen</h3>
            <p class="mt-0.5 text-xs text-base-content/60">
              Für Buchungen, deren Empfängertext von den anderen abweicht.
            </p>

            <form id="contract-tx-search-form" phx-change="search" phx-submit="search" class="mt-3">
              <input
                type="text"
                id="tx-search"
                name="q"
                value={@search_term}
                phx-debounce="300"
                placeholder="Empfänger, Zweck oder IBAN…"
                autocomplete="off"
                class="block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </form>

            <ul :if={@search_results != []} id="search-results" class="mt-3 divide-y divide-base-300">
              <li
                :for={tx <- @search_results}
                id={"result-#{tx.id}"}
                class="flex items-center justify-between gap-3 py-2 text-sm"
              >
                <div class="min-w-0">
                  <div class="truncate">{tx.payee || tx.payer || "—"}</div>
                  <div class="text-xs text-base-content/60">
                    {Calendar.strftime(tx.booking_date, "%d.%m.%Y")}
                  </div>
                </div>
                <div class="flex shrink-0 items-center gap-3">
                  <span class="font-mono tabular-nums">{Format.amount(tx.amount, tx.currency)}</span>
                  <button
                    type="button"
                    phx-click="add_tx"
                    phx-value-id={tx.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Zuordnen
                  </button>
                </div>
              </li>
            </ul>

            <p
              :if={@search_term != "" and @search_results == []}
              class="mt-3 text-xs text-base-content/60"
            >
              Keine passende Buchung gefunden.
            </p>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end

  ## Display helpers

  defp trend_label("rising"), do: "teurer"
  defp trend_label("falling"), do: "günstiger"
  defp trend_label("stable"), do: "stabil"
  defp trend_label(_), do: "offen"

  defp trend_classes("rising"), do: "bg-error/10 text-error"
  defp trend_classes("falling"), do: "bg-success/10 text-success"
  defp trend_classes("stable"), do: "bg-base-200 text-base-content/70"
  defp trend_classes(_), do: "bg-base-200 text-base-content/50"

  # Rising cost is bad news for an expense, so red — matching the trend badge.
  defp delta_text_class(nil), do: "text-base-content/40"

  defp delta_text_class(pct) when is_float(pct) do
    cond do
      pct > PriceHistory.stable_pct() -> "text-error"
      pct < -PriceHistory.stable_pct() -> "text-success"
      true -> "text-base-content/60"
    end
  end

  defp format_pct(nil), do: "—"

  defp format_pct(pct) when is_float(pct) do
    sign = if pct > 0, do: "+", else: ""
    sign <> String.replace(:erlang.float_to_binary(pct, decimals: 1), ".", ",") <> " %"
  end

  defp format_delta(nil), do: "—"

  defp format_delta(%Decimal{} = delta) do
    if Decimal.negative?(delta), do: Format.amount(delta), else: "+" <> Format.amount(delta)
  end

  defp cadence_label("monthly"), do: "monatlich"
  defp cadence_label("biweekly"), do: "zweiwöchentlich"
  defp cadence_label("quarterly"), do: "quartalsweise"
  defp cadence_label("semi_annual"), do: "halbjährlich"
  defp cadence_label("annual"), do: "jährlich"
  defp cadence_label(_), do: "Rhythmus offen"
end
