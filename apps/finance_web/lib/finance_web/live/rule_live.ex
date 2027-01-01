defmodule FinanceWeb.RuleLive do
  use FinanceWeb, :live_view

  alias Finance.Rule
  alias Finance.Transactions

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> assign(:preview, nil)
     |> assign(:query, "")
     |> load_data()}
  end

  # Coming from a booking's details column: open the form prefilled, either
  # for a new rule or with the booking's term OR-appended to an existing one.
  @impl true
  def handle_params(%{"new" => term} = params, _uri, socket) do
    attrs = %{"expression" => term, "name" => params["name"], "group_id" => params["group_id"]}

    {:noreply,
     socket
     |> assign(:editing, :new)
     |> assign(:form, to_form(Transactions.change_rule(%Rule{}, attrs)))
     |> assign_preview(term)}
  end

  def handle_params(%{"extend" => id, "term" => term}, _uri, socket) do
    rule = Transactions.get_rule!(socket.assigns.current_scope, id)
    expression = "#{rule.expression} OR #{term}"

    {:noreply,
     socket
     |> assign(:editing, rule.id)
     |> assign(:form, to_form(Transactions.change_rule(rule, %{"expression" => expression})))
     |> assign_preview(expression)}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, :new)
     |> assign(:form, to_form(Transactions.change_rule(%Rule{})))
     |> assign(:preview, nil)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    rule = Transactions.get_rule!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:editing, rule.id)
     |> assign(:form, to_form(Transactions.change_rule(rule)))
     |> assign_preview(rule.expression)}
  end

  def handle_event("search", %{"q" => query}, socket) do
    {:noreply, assign(socket, :query, query)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil, preview: nil)}
  end

  def handle_event("validate", %{"rule" => attrs}, socket) do
    changeset =
      socket
      |> editing_rule()
      |> Transactions.change_rule(attrs)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:form, to_form(changeset))
     |> assign_preview(attrs["expression"])}
  end

  def handle_event("save", %{"rule" => attrs}, socket) do
    result =
      case socket.assigns.editing do
        :new ->
          Transactions.create_rule(socket.assigns.current_scope, attrs)

        id when is_integer(id) ->
          Transactions.update_rule(
            Transactions.get_rule!(socket.assigns.current_scope, id),
            attrs
          )
      end

    case result do
      {:ok, %{applied: applied}} ->
        {:noreply,
         socket
         |> put_flash(:info, save_message(applied))
         |> assign(editing: nil, form: nil, preview: nil)
         |> load_data()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    rule = Transactions.get_rule!(socket.assigns.current_scope, id)
    {:ok, _} = Transactions.delete_rule(rule)

    {:noreply,
     socket
     |> put_flash(:info, "Regel gelöscht.")
     |> load_data()}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    rule = Transactions.get_rule!(socket.assigns.current_scope, id)
    {:ok, _} = Transactions.update_rule(rule, %{"active" => to_string(!rule.active)})

    {:noreply, load_data(socket)}
  end

  def handle_event("move", %{"id" => id, "dir" => dir}, socket) do
    direction = if dir == "up", do: :up, else: :down

    {:ok, _} =
      Transactions.move_rule(
        socket.assigns.current_scope,
        Transactions.get_rule!(socket.assigns.current_scope, id),
        direction
      )

    {:noreply, load_data(socket)}
  end

  def handle_event("apply_all", _params, socket) do
    applied = Transactions.apply_rules_to_pending(socket.assigns.current_scope)

    {:noreply,
     socket
     |> put_flash(:info, apply_open_message(applied))
     |> load_data()}
  end

  def handle_event("apply_everything", _params, socket) do
    applied = Transactions.apply_rules_to_all(socket.assigns.current_scope)

    {:noreply,
     socket
     |> put_flash(:info, apply_everything_message(applied))
     |> load_data()}
  end

  defp apply_open_message(0),
    do: "Keine offene Buchung passte zu einer Regel."

  defp apply_open_message(n),
    do: "Regeln auf #{n} offene #{ngettext("Buchung", "Buchungen", n)} angewendet."

  defp apply_everything_message(0),
    do: "Keine Buchung geändert (aufgeteilte Buchungen bleiben geschützt)."

  defp apply_everything_message(n),
    do:
      "Regeln auf #{n} #{ngettext("Buchung", "Buchungen", n)} angewendet — aufgeteilte blieben geschützt."

  defp editing_rule(socket) do
    case socket.assigns.editing do
      :new -> %Rule{}
      id when is_integer(id) -> Transactions.get_rule!(socket.assigns.current_scope, id)
    end
  end

  defp save_message(0), do: "Regel gespeichert. Keine bestehende Buchung betroffen."

  defp save_message(n),
    do: "Regel gespeichert und auf #{n} #{ngettext("Buchung", "Buchungen", n)} angewendet."

  # Live preview of which bookings the expression would match. Blank input
  # shows nothing; a syntax error is shown by the form field itself.
  defp assign_preview(socket, source) when is_binary(source) and source != "" do
    preview =
      case Transactions.preview_rule(socket.assigns.current_scope, source) do
        {:ok, result} -> result
        {:error, _message} -> nil
      end

    assign(socket, :preview, preview)
  end

  defp assign_preview(socket, _source), do: assign(socket, :preview, nil)

  # Rules matching the search query, each paired with its index in the full
  # list so the move buttons keep acting on the real first-match-wins order.
  defp visible_rules(rules, query) do
    indexed = Enum.with_index(rules)

    case query |> String.trim() |> String.downcase() do
      "" -> indexed
      term -> Enum.filter(indexed, fn {rule, _idx} -> rule_matches?(rule, term) end)
    end
  end

  defp rule_matches?(rule, term) do
    [rule.name, rule.expression, rule.group && rule.group.name | rule.tags]
    |> Enum.any?(&(is_binary(&1) and String.contains?(String.downcase(&1), term)))
  end

  defp load_data(socket) do
    socket
    |> assign(:rules, Transactions.list_rules(socket.assigns.current_scope))
    |> assign(:groups, Finance.CategoryGroups.category_options(socket.assigns.current_scope))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Regeln
        <:subtitle>
          Regeln in MoneyMoney-Syntax. Die erste passende Regel gewinnt.
        </:subtitle>
        <:actions>
          <button
            :if={@rules != []}
            type="button"
            id="apply-all-rules-button"
            phx-click="apply_all"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            <.icon name="hero-bolt-mini" class="size-4 align-text-bottom" />
            Auf offene Buchungen anwenden
          </button>
          <button
            :if={@rules != []}
            type="button"
            id="apply-everything-rules-button"
            phx-click="apply_everything"
            data-confirm="Regeln auf alle Buchungen anwenden? Auch manuell gesetzte Kategorien werden überschrieben, nur aufgeteilte Buchungen bleiben geschützt."
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            <.icon name="hero-bolt-mini" class="size-4 align-text-bottom" />
            Auf alle Buchungen anwenden
          </button>
          <button
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            + Regel
          </button>
        </:actions>
      </.header>

      <div
        :if={@editing != nil}
        id="rule-form-wrapper"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing == :new, do: "Neue Regel", else: "Regel bearbeiten"}
        </h2>

        <.form for={@form} id="rule-form" phx-change="validate" phx-submit="save" class="space-y-4">
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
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
            </div>

            <div>
              <label class="text-xs text-base-content/70">Kategorie zuweisen</label>
              <select
                name={@form[:group_id].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— wählen —</option>
                <option
                  :for={{label, id} <- @groups}
                  value={id}
                  selected={to_string(id) == to_string(@form[:group_id].value)}
                >
                  {label}
                </option>
              </select>
              <p
                :for={msg <- Enum.map(@form[:group_id].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label class="text-xs text-base-content/70">
              Tags hinzufügen <span class="text-base-content/40">— optional, Komma-getrennt</span>
            </label>
            <input
              type="text"
              name={@form[:tags].name}
              value={tags_value(@form[:tags].value)}
              placeholder="z.B. online, abo"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>

          <div>
            <label for="rule-expression" class="text-xs font-medium text-base-content/70">
              Regel <span class="text-base-content/40">— MoneyMoney-Syntax</span>
            </label>
            <textarea
              id="rule-expression"
              name={@form[:expression].name}
              rows="3"
              phx-debounce="300"
              spellcheck="false"
              placeholder="z.B. name:AMAZON OR purpose:&quot;AMZN Mktp&quot;"
              class={[
                "mt-1 block w-full rounded-md border bg-base-100 px-3 py-2 font-mono text-sm",
                if(@form[:expression].errors != [],
                  do: "border-error",
                  else: "border-base-300"
                )
              ]}
            ><%= Phoenix.HTML.Form.normalize_value("textarea", @form[:expression].value) %></textarea>
            <p
              :for={msg <- Enum.map(@form[:expression].errors, &translate_error/1)}
              id="rule-expression-error"
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>

            <details id="rule-syntax-help" class="mt-2 text-xs text-base-content/60">
              <summary class="cursor-pointer select-none hover:text-base-content">
                Syntax-Hilfe
              </summary>
              <ul class="mt-2 space-y-1 pl-4 list-disc" phx-no-curly-interpolation>
                <li>
                  Wörter treffen ganze Wörter in Empfänger, Zahler und Verwendungszweck,
                  ohne Groß-/Kleinschreibung: <code>Rewe</code>
                </li>
                <li>
                  Platzhalter <code>*</code>
                  und <code>?</code>
                  für Wortteile: <code>Blumen*</code>, <code>*AMZN*</code>
                </li>
                <li>Wortfolge in Anführungszeichen: <code>"Bahn AG"</code></li>
                <li>
                  <code>AND</code>, <code>OR</code>, <code>NOT</code>
                  (groß geschrieben) und Klammern: <code>"EC-Karte" AND (NOT "Barauszahlung")</code>
                </li>
                <li>
                  Felder: <code>name:</code>
                  (Empfänger und Zahler), <code>payee:</code>, <code>payer:</code>, <code>purpose:</code>, <code>comment:</code>, <code>booking_text:</code>, <code>reference:</code>, <code>mandate:</code>, <code>creditor_id:</code>, <code>currency:</code>, <code>remote_account:</code>,
                  <code>local_account:</code>
                  (IBAN oder Name des eigenen Kontos, z. B. <code>local_account:*Tagesgeld*</code>) — ohne Leerzeichen nach dem Doppelpunkt
                </li>
                <li>
                  Betrag: <code>amount&lt;-50</code>, <code>amount&gt;0,00</code>,
                  auch <code>=</code>, <code>!=</code>, <code>&lt;=</code>, <code>&gt;=</code> —
                  Ausgaben sind negativ
                </li>
                <li>Reguläre Ausdrücke: <code>/GA NR[0-9]{8}/</code></li>
              </ul>
            </details>

            <div
              :if={@preview}
              id="rule-preview"
              class="mt-3 rounded-md border border-base-300 bg-base-200/40 p-3"
            >
              <p class="text-xs font-medium text-base-content/70">
                Vorschau: trifft
                <span id="rule-preview-count" class="tabular-nums">{@preview.count}</span>
                {ngettext("Buchung", "Buchungen", @preview.count)}
              </p>
              <ul :if={@preview.sample != []} class="mt-2 divide-y divide-base-300 text-xs">
                <li
                  :for={t <- @preview.sample}
                  id={"rule-preview-#{t.id}"}
                  class="flex items-baseline gap-3 py-1"
                >
                  <span class="w-20 shrink-0 tabular-nums text-base-content/50">
                    {Calendar.strftime(t.booking_date, "%d.%m.%Y")}
                  </span>
                  <span class="min-w-0 flex-1 truncate">
                    {t.payee || t.payer} <span class="text-base-content/50">{t.purpose}</span>
                  </span>
                  <span class="shrink-0 text-base-content/50">{t.group && t.group.name}</span>
                  <span class="w-20 shrink-0 text-right tabular-nums whitespace-nowrap">
                    {Format.amount(t.amount, t.currency)}
                  </span>
                </li>
              </ul>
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
              phx-click="cancel"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <form
        :if={@rules != []}
        id="rule-search-form"
        phx-change="search"
        phx-submit="search"
        class="mb-3"
      >
        <div class="relative">
          <.icon
            name="hero-magnifying-glass-mini"
            class="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-base-content/40"
          />
          <input
            type="search"
            id="rule-search"
            name="q"
            value={@query}
            phx-debounce="200"
            placeholder="Regel, Ausdruck, Kategorie oder Tag suchen…"
            autocomplete="off"
            class="block w-full rounded-md border border-base-300 bg-base-100 py-1.5 pl-9 pr-3 text-sm"
          />
        </div>
      </form>

      <div class="rounded-lg border border-base-300 bg-base-100 overflow-hidden">
        <table class="responsive-table w-full text-sm">
          <thead class="bg-base-200 text-base-content/70">
            <tr>
              <th class="px-4 py-2 text-left font-medium w-16">#</th>
              <th class="px-4 py-2 text-left font-medium">Regel</th>
              <th class="px-4 py-2 text-left font-medium">Ausdruck</th>
              <th class="px-4 py-2 text-left font-medium">Aktion</th>
              <th class="px-4 py-2 text-right font-medium w-44">Aktionen</th>
            </tr>
          </thead>
          <tbody>
            <tr :if={@rules == []}>
              <td colspan="5" class="px-4 py-8 text-center text-base-content/60">
                Noch keine Regeln.
              </td>
            </tr>
            <tr :if={@rules != [] and visible_rules(@rules, @query) == []} id="rule-search-empty">
              <td colspan="5" class="px-4 py-8 text-center text-base-content/60">
                Keine Regel passt zu „{@query}“.
              </td>
            </tr>
            <tr
              :for={{rule, idx} <- visible_rules(@rules, @query)}
              id={"rule-row-#{rule.id}"}
              class="border-t border-base-300"
            >
              <td class="px-4 py-2 text-base-content/60" data-label="Reihenfolge">
                <div class="flex items-center gap-1">
                  <button
                    type="button"
                    phx-click="move"
                    phx-value-id={rule.id}
                    phx-value-dir="up"
                    disabled={idx == 0}
                    class="rounded border border-base-300 px-1 disabled:opacity-30 hover:bg-base-200"
                  >
                    <.icon name="hero-chevron-up-mini" class="size-3" />
                  </button>
                  <button
                    type="button"
                    phx-click="move"
                    phx-value-id={rule.id}
                    phx-value-dir="down"
                    disabled={idx == length(@rules) - 1}
                    class="rounded border border-base-300 px-1 disabled:opacity-30 hover:bg-base-200"
                  >
                    <.icon name="hero-chevron-down-mini" class="size-3" />
                  </button>
                </div>
              </td>
              <td class="responsive-table-title px-4 py-2">
                <span class="font-medium">{rule.name}</span>
                <span
                  :if={rule.tags != []}
                  class="ml-2 text-xs text-base-content/50"
                >
                  + Tags: {Enum.join(rule.tags, ", ")}
                </span>
              </td>
              <td class="px-4 py-2" data-label="Ausdruck">
                <code class="font-mono text-xs text-base-content/70 break-all">
                  {rule.expression}
                </code>
              </td>
              <td class="px-4 py-2" data-label="Aktion">
                <span class="rounded-full bg-primary/10 px-2 py-0.5 text-xs text-primary">
                  {rule.group && rule.group.name}
                </span>
              </td>
              <td class="px-4 py-2 text-right whitespace-nowrap" data-label="Aktionen">
                <button
                  type="button"
                  phx-click="toggle"
                  phx-value-id={rule.id}
                  class={[
                    "rounded-md border px-2 py-1 text-xs",
                    if(rule.active,
                      do: "border-success/40 text-success hover:bg-success/10",
                      else: "border-base-300 text-base-content/50 hover:bg-base-200"
                    )
                  ]}
                >
                  {if rule.active, do: "Aktiv", else: "Inaktiv"}
                </button>
                <button
                  type="button"
                  phx-click="edit"
                  phx-value-id={rule.id}
                  class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                >
                  Bearbeiten
                </button>
                <button
                  type="button"
                  phx-click="delete"
                  phx-value-id={rule.id}
                  data-confirm={"Regel „#{rule.name}“ wirklich löschen?"}
                  class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                >
                  Löschen
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end

  # Tags can be a list (from the struct) or a raw string (mid-edit). Render
  # either as a comma-separated string for the text input.
  defp tags_value(value) when is_list(value), do: Enum.join(value, ", ")
  defp tags_value(value) when is_binary(value), do: value
  defp tags_value(_), do: ""
end
