defmodule FinanceWeb.CategoryLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.CategoryGroup
  alias Finance.CategoryGroups
  alias Finance.Transactions
  alias Finance.TransactionGroup

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> assign(:editing_group, nil)
     |> assign(:group_form, nil)
     |> assign(:accounts, Accounts.list_accounts(socket.assigns.current_scope))
     |> assign(:currencies, Transactions.list_currencies(socket.assigns.current_scope))
     |> load_groups()}
  end

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply,
     socket
     |> assign(editing_group: nil, group_form: nil)
     |> assign(:editing, :new)
     |> assign(:form, to_form(Transactions.change_group(%TransactionGroup{})))}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    group = Transactions.get_group!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(editing_group: nil, group_form: nil)
     |> assign(:editing, group.id)
     |> assign(:form, to_form(Transactions.change_group(group)))}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  def handle_event("validate", %{"transaction_group" => attrs}, socket) do
    changeset =
      case socket.assigns.editing do
        :new ->
          Transactions.change_group(%TransactionGroup{}, attrs)

        id when is_integer(id) ->
          Transactions.change_group(
            Transactions.get_group!(socket.assigns.current_scope, id),
            attrs
          )
      end

    {:noreply, assign(socket, :form, to_form(Map.put(changeset, :action, :validate)))}
  end

  def handle_event("save", %{"transaction_group" => attrs}, socket) do
    result =
      case socket.assigns.editing do
        :new ->
          Transactions.create_group(socket.assigns.current_scope, attrs)

        id when is_integer(id) ->
          Transactions.update_group(
            Transactions.get_group!(socket.assigns.current_scope, id),
            attrs
          )
      end

    case result do
      {:ok, _group} ->
        {:noreply,
         socket
         |> put_flash(:info, "Kategorie gespeichert.")
         |> assign(editing: nil, form: nil)
         |> load_groups()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    group = Transactions.get_group!(socket.assigns.current_scope, id)
    {:ok, _} = Transactions.delete_group(group)

    {:noreply,
     socket
     |> put_flash(:info, "Kategorie gelöscht. Zugeordnete Buchungen verlieren ihre Kategorie.")
     |> load_groups()}
  end

  # ── Category groups ──────────────────────────────────────────────────────

  def handle_event("new_group", _params, socket) do
    {:noreply,
     socket
     |> assign(editing: nil, form: nil)
     |> assign(:editing_group, :new)
     |> assign(:group_form, to_form(CategoryGroups.change(%CategoryGroup{})))}
  end

  def handle_event("edit_group", %{"id" => id}, socket) do
    group = CategoryGroups.get!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(editing: nil, form: nil)
     |> assign(:editing_group, group.id)
     |> assign(:group_form, to_form(CategoryGroups.change(group)))}
  end

  def handle_event("cancel_group", _params, socket) do
    {:noreply, assign(socket, editing_group: nil, group_form: nil)}
  end

  def handle_event("save_group", %{"category_group" => attrs}, socket) do
    scope = socket.assigns.current_scope
    attrs = Map.update(attrs, "parent_id", nil, &blank_to_nil/1)

    result =
      case socket.assigns.editing_group do
        :new -> CategoryGroups.create(scope, attrs)
        id -> CategoryGroups.update(scope, CategoryGroups.get!(scope, id), attrs)
      end

    case result do
      {:ok, _group} ->
        {:noreply,
         socket
         |> put_flash(:info, "Gruppe gespeichert.")
         |> assign(editing_group: nil, group_form: nil)
         |> load_groups()}

      {:error, changeset} ->
        {:noreply, assign(socket, :group_form, to_form(changeset))}
    end
  end

  def handle_event("delete_group", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case CategoryGroups.delete(scope, CategoryGroups.get!(scope, id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Gruppe gelöscht. Ihr Inhalt ist eine Ebene nach oben gerückt.")
         |> load_groups()}

      {:error, :name_conflict} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Gruppe nicht gelöscht: Eine Untergruppe heißt wie eine Gruppe auf der Ebene darüber."
         )}
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp load_groups(socket) do
    scope = socket.assigns.current_scope

    split_counts =
      scope
      |> Transactions.list_groups_with_split_counts()
      |> Map.new(&{&1.id, &1.split_count})

    tree = CategoryGroups.tree(scope)

    socket
    |> assign(:rows, tree_rows(tree, split_counts))
    |> assign(:group_options, CategoryGroups.group_options(scope))
  end

  # Flattens the tree into table rows: groups first (with the summed budget of
  # every category below), then categories, ungrouped categories at the end.
  defp tree_rows(%{groups: groups, categories: categories}, split_counts) do
    Enum.flat_map(groups, &group_rows(&1, 0, split_counts)) ++
      Enum.map(categories, &category_row(&1, 0, split_counts))
  end

  defp group_rows(
         %{group: group, children: children, categories: categories} = node,
         depth,
         counts
       ) do
    [
      %{
        kind: :group,
        group: group,
        depth: depth,
        budget: budget_sum(node, group.currency || "EUR")
      }
    ] ++
      Enum.flat_map(children, &group_rows(&1, depth + 1, counts)) ++
      Enum.map(categories, &category_row(&1, depth + 1, counts))
  end

  defp category_row(category, depth, counts) do
    %{
      kind: :category,
      category: Map.put(category, :split_count, Map.get(counts, category.id, 0)),
      depth: depth
    }
  end

  # Only categories in the group's currency contribute; a budget in another
  # currency must not be added to this sum (SPECIFICATION.md §6.11.5).
  defp budget_sum(%{children: children, categories: categories}, currency) do
    own =
      for category <- categories,
          (category.currency || "EUR") == currency,
          not is_nil(category.budget_amount),
          do: {category.budget_amount, category.budget_interval}

    nested = children |> Enum.map(&budget_sum(&1, currency)) |> Enum.reject(&is_nil/1)
    entries = own ++ nested

    case entries do
      [] ->
        nil

      [{_amount, interval} | rest] ->
        if Enum.all?(rest, &(elem(&1, 1) == interval)) do
          %{
            amount:
              Enum.reduce(entries, Decimal.new(0), fn {amount, _}, acc ->
                Decimal.add(acc, amount)
              end),
            interval: interval
          }
        else
          nil
        end
    end
  end

  defp interval_options do
    Enum.map(
      TransactionGroup.budget_intervals(),
      &{TransactionGroup.budget_interval_label(&1), &1}
    )
  end

  # Group options for the parent select: a group must not move into itself or
  # one of its subgroups.
  defp parent_options(scope, :new), do: CategoryGroups.group_options(scope)
  defp parent_options(scope, id), do: CategoryGroups.group_options(scope, id)

  defp indent(depth), do: "--depth: #{depth}"

  attr :color, :string, default: nil

  defp color_dot(assigns) do
    ~H"""
    <span
      :if={@color}
      class="size-3 shrink-0 rounded-full"
      style={"background-color: #{@color}"}
    />
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Kategorien
        <:subtitle>Kategorien und Budgets pflegen</:subtitle>
        <:actions>
          <button
            type="button"
            id="new-category-group"
            phx-click="new_group"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            + Gruppe
          </button>
          <button
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            + Kategorie
          </button>
        </:actions>
      </.header>

      <div
        :if={@editing_group != nil}
        id="category-group-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing_group == :new, do: "Neue Gruppe", else: "Gruppe bearbeiten"}
        </h2>

        <.form for={@group_form} phx-submit="save_group" class="space-y-3">
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
              <input
                type="text"
                name={@group_form[:name].name}
                value={Phoenix.HTML.Form.normalize_value("text", @group_form[:name].value)}
                required
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
              <p
                :for={msg <- Enum.map(@group_form[:name].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">Übergeordnete Gruppe</label>
              <select
                name={@group_form[:parent_id].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— oberste Ebene —</option>
                <option
                  :for={{label, id} <- parent_options(@current_scope, @editing_group)}
                  value={id}
                  selected={to_string(id) == to_string(@group_form[:parent_id].value)}
                >
                  {label}
                </option>
              </select>
              <p
                :for={msg <- Enum.map(@group_form[:parent_id].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label class="text-xs text-base-content/70">Währung</label>
            <select
              name={@group_form[:currency].name}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            >
              {Phoenix.HTML.Form.options_for_select(
                @currencies,
                @group_form[:currency].value || "EUR"
              )}
            </select>
            <p class="mt-1 text-xs text-base-content/50">
              Summen dieser Gruppe werden nur in dieser Währung gebildet.
            </p>
          </div>

          <div>
            <label class="text-xs text-base-content/70">Farbe</label>
            <input
              type="text"
              name={@group_form[:color].name}
              value={Phoenix.HTML.Form.normalize_value("text", @group_form[:color].value)}
              placeholder="#f7931a"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
            />
            <p
              :for={msg <- Enum.map(@group_form[:color].errors, &translate_error/1)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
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
              phx-click="cancel_group"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div
        :if={@editing != nil}
        id="category-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing == :new, do: "Neue Kategorie", else: "Kategorie bearbeiten"}
        </h2>

        <.form
          for={@form}
          id="category-edit-form"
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

          <div>
            <label class="text-xs text-base-content/70">Gruppe</label>
            <select
              name={@form[:category_group_id].name}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            >
              <option value="">— keine Gruppe —</option>
              <option
                :for={{label, id} <- @group_options}
                value={id}
                selected={to_string(id) == to_string(@form[:category_group_id].value)}
              >
                {label}
              </option>
            </select>
            <p
              :for={msg <- Enum.map(@form[:category_group_id].errors, &translate_error/1)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
          </div>

          <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <.input
              field={@form[:budget_amount]}
              type="number"
              step="0.01"
              min="0"
              label="Budget · optional, gilt für einen vollen Zeitraum"
              class={input_class() <> " tabular-nums"}
            />
            <.input
              field={@form[:budget_interval]}
              type="select"
              label="Budget-Zeitraum"
              options={interval_options()}
            />
          </div>

          <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <.input
              field={@form[:currency]}
              type="select"
              label="Währung"
              options={Enum.map(@currencies, &{&1, &1})}
            />
            <.input
              field={@form[:apply_to_account_id]}
              type="select"
              label="Budget nur für Konto · optional"
              prompt="— alle Konten —"
              options={Enum.map(@accounts, &{&1.name, &1.id})}
            />
            <.input
              field={@form[:color]}
              label="Farbe (#RRGGBB) · optional"
              placeholder="#f7931a"
              class={input_class() <> " font-mono"}
            />
          </div>

          <div class="flex flex-wrap gap-4">
            <.input field={@form[:show_in_reports]} type="checkbox" label="In Berichten zeigen" />
            <.input field={@form[:show_in_diagrams]} type="checkbox" label="In Diagrammen zeigen" />
            <.input
              field={@form[:transfer]}
              type="checkbox"
              label="Umbuchung – weder Einnahme noch Ausgabe"
            />
            <.input
              field={@form[:net_refunds]}
              type="checkbox"
              label="Erstattungen mit Ausgaben verrechnen"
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
              phx-click="cancel"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div class="rounded-lg border border-base-300 bg-base-100 overflow-hidden">
        <table class="responsive-table w-full text-sm">
          <thead class="bg-base-200 text-base-content/70">
            <tr>
              <th class="px-4 py-2 text-left font-medium">Name</th>
              <th class="px-4 py-2 text-right font-medium w-32">Budget</th>
              <th class="px-4 py-2 text-right font-medium w-32">Aktionen</th>
            </tr>
          </thead>
          <tbody>
            <tr :if={@rows == []}>
              <td colspan="3" class="px-4 py-8 text-center text-base-content/60">
                Noch keine Kategorien.
              </td>
            </tr>
            <%= for row <- @rows do %>
              <tr
                :if={row.kind == :group}
                id={"category-group-row-#{row.group.id}"}
                data-depth={row.depth}
                class="border-t border-base-300 bg-base-200/40"
              >
                <td
                  class="responsive-table-title tree-indent py-2 pr-4 font-semibold"
                  style={indent(row.depth)}
                >
                  <span class="inline-flex items-center gap-2">
                    <.color_dot color={row.group.color} />
                    <.icon name="hero-folder-mini" class="size-4 text-base-content/50" />
                    {row.group.name}
                  </span>
                </td>
                <td
                  class="px-4 py-2 text-right font-mono tabular-nums text-base-content/60"
                  data-label="Budget"
                >
                  <span :if={is_nil(row.budget)} class="text-base-content/40">—</span>
                  <span :if={not is_nil(row.budget)} title="Summe der Budgets in dieser Gruppe">
                    {Format.amount(row.budget.amount, row.group.currency)}
                    <span class="text-xs text-base-content/50">
                      {TransactionGroup.budget_interval_label(row.budget.interval)}
                    </span>
                  </span>
                </td>
                <td class="px-4 py-2 text-right whitespace-nowrap" data-label="Aktionen">
                  <button
                    type="button"
                    phx-click="edit_group"
                    phx-value-id={row.group.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Bearbeiten
                  </button>
                  <button
                    type="button"
                    phx-click="delete_group"
                    phx-value-id={row.group.id}
                    data-confirm={"Gruppe „#{row.group.name}“ löschen? Untergruppen und Kategorien rücken eine Ebene nach oben."}
                    class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                  >
                    Löschen
                  </button>
                </td>
              </tr>
              <tr
                :if={row.kind == :category}
                id={"group-row-#{row.category.id}"}
                data-depth={row.depth}
                class="border-t border-base-300"
              >
                <td
                  class="responsive-table-title tree-indent py-2 pr-4 font-medium"
                  style={indent(row.depth)}
                >
                  <span class="inline-flex items-center gap-2">
                    <.color_dot color={row.category.color} />
                    {row.category.name}
                    <span
                      :if={not row.category.show_in_reports or not row.category.show_in_diagrams}
                      title="In Auswertungen ausgeblendet"
                    >
                      <.icon name="hero-eye-slash" class="size-4 text-base-content/40" />
                    </span>
                    <span
                      :if={row.category.transfer}
                      id={"category-transfer-#{row.category.id}"}
                      title="Umbuchung – weder Einnahme noch Ausgabe"
                    >
                      <.icon name="hero-arrows-right-left" class="size-4 text-base-content/40" />
                    </span>
                    <span
                      :if={row.category.net_refunds}
                      title="Erstattungen werden mit Ausgaben verrechnet"
                    >
                      <.icon name="hero-arrow-uturn-left" class="size-4 text-base-content/40" />
                    </span>
                  </span>
                </td>
                <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Budget">
                  <span :if={is_nil(row.category.budget_amount)} class="text-base-content/40">—</span>
                  <span :if={not is_nil(row.category.budget_amount)}>
                    {Format.amount(row.category.budget_amount, row.category.currency)}
                    <span class="text-xs text-base-content/50">
                      {TransactionGroup.budget_interval_label(row.category.budget_interval)}
                    </span>
                  </span>
                </td>
                <td class="px-4 py-2 text-right whitespace-nowrap" data-label="Aktionen">
                  <button
                    type="button"
                    phx-click="edit"
                    phx-value-id={row.category.id}
                    class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
                  >
                    Bearbeiten
                  </button>
                  <button
                    type="button"
                    phx-click="delete"
                    phx-value-id={row.category.id}
                    data-confirm={delete_confirm_message(row.category)}
                    class="rounded-md border border-error/40 px-2 py-1 text-xs text-error hover:bg-error/10"
                  >
                    Löschen
                  </button>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end

  # Dynamic confirm: if the category is used by split parts, mention them in
  # addition to the standard "transactions lose their group" warning. Keeps
  # the user from quietly destroying split categories.
  defp delete_confirm_message(%{name: name, split_count: 0}) do
    ~s|Kategorie „#{name}" wirklich löschen? Zugeordnete Buchungen verlieren ihre Kategorie.|
  end

  defp delete_confirm_message(%{name: name, split_count: n}) when n > 0 do
    parts_str = "#{n} #{ngettext("Teilbuchung", "Teilbuchungen", n)}"

    ~s|Kategorie „#{name}" ist in #{parts_str} einer Splitbuchung verwendet. Beim Löschen verlieren diese Teile ihre Kategorie. Trotzdem löschen?|
  end

  # When `:split_count` isn't preloaded (shouldn't happen via the LiveView),
  # fall back to the simple message.
  defp delete_confirm_message(%{name: name}) do
    ~s|Kategorie „#{name}" wirklich löschen? Zugeordnete Buchungen verlieren ihre Kategorie.|
  end
end
