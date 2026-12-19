defmodule FinanceWeb.SavingsLive do
  use FinanceWeb, :live_view

  alias Finance.Savings
  alias Finance.SavingsGoal

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> load_goals()}
  end

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, :new)
     |> assign(:form, to_form(Savings.change_goal(%SavingsGoal{})))}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    goal = Savings.get_goal!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:editing, goal.id)
     |> assign(:form, to_form(Savings.change_goal(goal)))}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  def handle_event("validate", %{"savings_goal" => attrs}, socket) do
    changeset =
      case socket.assigns.editing do
        :new ->
          Savings.change_goal(%SavingsGoal{}, attrs)

        id when is_integer(id) ->
          Savings.change_goal(Savings.get_goal!(socket.assigns.current_scope, id), attrs)
      end

    {:noreply, assign(socket, :form, to_form(Map.put(changeset, :action, :validate)))}
  end

  def handle_event("save", %{"savings_goal" => attrs}, socket) do
    result =
      case socket.assigns.editing do
        :new ->
          Savings.create_goal(socket.assigns.current_scope, attrs)

        id when is_integer(id) ->
          Savings.update_goal(Savings.get_goal!(socket.assigns.current_scope, id), attrs)
      end

    case result do
      {:ok, _goal} ->
        {:noreply,
         socket
         |> put_flash(:info, "Sparziel gespeichert.")
         |> assign(editing: nil, form: nil)
         |> load_goals()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    goal = Savings.get_goal!(socket.assigns.current_scope, id)
    {:ok, _} = Savings.delete_goal(goal)

    {:noreply,
     socket
     |> put_flash(:info, "Sparziel gelöscht.")
     |> load_goals()}
  end

  defp load_goals(socket),
    do: assign(socket, :goals, Savings.list_goals(socket.assigns.current_scope))

  defp bar_color(pct) when pct >= 100, do: "bg-success"
  defp bar_color(pct) when pct >= 75, do: "bg-warning"
  defp bar_color(_), do: "bg-primary"

  defp format_date(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")
  defp format_date(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Sparziele
        <:subtitle>Eigene Töpfe und ihre Fortschritte</:subtitle>
        <:actions>
          <button
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            + Sparziel
          </button>
        </:actions>
      </.header>

      <div
        :if={@editing != nil}
        id="savings-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing == :new, do: "Neues Sparziel", else: "Sparziel bearbeiten"}
        </h2>

        <.form
          for={@form}
          id="savings-goal-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-3"
        >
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

          <div class="grid grid-cols-2 gap-3">
            <div>
              <label class="text-xs text-base-content/70">Zielbetrag (€)</label>
              <input
                type="number"
                step="0.01"
                min="0"
                name={@form[:target_amount].name}
                value={Phoenix.HTML.Form.normalize_value("number", @form[:target_amount].value)}
                required
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
              <p
                :for={msg <- Enum.map(@form[:target_amount].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">Aktueller Stand (€)</label>
              <input
                type="number"
                step="0.01"
                min="0"
                name={@form[:current_amount].name}
                value={Phoenix.HTML.Form.normalize_value("number", @form[:current_amount].value)}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
              <p
                :for={msg <- Enum.map(@form[:current_amount].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label class="text-xs text-base-content/70">
              Zieldatum (optional)
            </label>
            <input
              type="date"
              name={@form[:target_date].name}
              value={Phoenix.HTML.Form.normalize_value("date", @form[:target_date].value)}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>

          <div>
            <label class="text-xs text-base-content/70">Notiz (optional)</label>
            <textarea
              name={@form[:description].name}
              rows="2"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            ><%= Phoenix.HTML.Form.normalize_value("textarea", @form[:description].value) %></textarea>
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

      <div
        :if={@goals == []}
        id="savings-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Sparziele angelegt. Lege ein erstes an, z. B. „Notgroschen 5.000 €"
        oder „Urlaubskasse 1.500 €".
      </div>

      <div id="savings-goals" class="space-y-3">
        <div
          :for={g <- @goals}
          id={"savings-goal-#{g.id}"}
          class="rounded-lg border border-base-300 bg-base-100 p-4"
        >
          <div class="flex flex-col gap-1 sm:flex-row sm:items-baseline sm:justify-between sm:gap-3">
            <div class="min-w-0">
              <div class="font-medium truncate">{g.name}</div>
              <div :if={g.description} class="mt-0.5 text-xs text-base-content/60 truncate">
                {g.description}
              </div>
            </div>
            <div class="text-left sm:text-right">
              <div class="whitespace-nowrap font-mono tabular-nums text-sm">
                {Format.amount(g.current_amount)} / {Format.amount(g.target_amount)}
              </div>
              <div :if={g.target_date} class="text-xs text-base-content/50">
                bis {format_date(g.target_date)}
              </div>
            </div>
          </div>
          <div class="mt-3 flex items-center gap-3">
            <div class="flex-1 h-2 rounded-full bg-base-200 overflow-hidden">
              <div
                class={["h-full transition-[width]", bar_color(SavingsGoal.progress_pct(g))]}
                style={"width: #{min(SavingsGoal.progress_pct(g), 100)}%"}
              />
            </div>
            <span class="w-16 text-right text-xs font-medium tabular-nums">
              {round(SavingsGoal.progress_pct(g))} %
            </span>
          </div>
          <div class="mt-3 flex justify-end gap-2 text-xs">
            <button
              type="button"
              phx-click="edit"
              phx-value-id={g.id}
              class="rounded-md border border-base-300 px-2 py-1 hover:bg-base-200"
            >
              Bearbeiten
            </button>
            <button
              type="button"
              phx-click="delete"
              phx-value-id={g.id}
              data-confirm={"Sparziel \"#{g.name}\" wirklich löschen?"}
              class="rounded-md border border-error/40 px-2 py-1 text-error hover:bg-error/10"
            >
              Löschen
            </button>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
