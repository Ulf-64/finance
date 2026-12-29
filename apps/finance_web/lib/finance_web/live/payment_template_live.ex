defmodule FinanceWeb.PaymentTemplateLive do
  @moduledoc """
  Payment templates, organised in groups. A template prefills the transfer
  form in the outbox; it is never sent itself. A double click opens either the
  editable form or — when enabled in the settings — a confirmation view.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.Payments.PaymentTemplate
  alias Finance.PaymentTemplates
  alias Finance.Recipients
  alias Finance.Settings

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(form: nil, editing: nil)
     |> assign(group_form: to_form(%{"name" => ""}, as: :group))
     |> assign(recipients: Recipients.list(socket.assigns.current_scope))
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    templates = PaymentTemplates.list(scope)
    groups = PaymentTemplates.list_groups(scope)

    sections =
      Enum.map(groups, &{&1, Enum.filter(templates, fn t -> t.group_id == &1.id end)}) ++
        [{nil, Enum.filter(templates, &is_nil(&1.group_id))}]

    assign(socket, groups: groups, sections: sections, empty?: templates == [] and groups == [])
  end

  defp open_form(socket, template) do
    assign(socket, editing: template, form: to_form(PaymentTemplates.change(template)))
  end

  @impl true
  def handle_event("new", _params, socket), do: {:noreply, open_form(socket, %PaymentTemplate{})}

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, open_form(socket, PaymentTemplates.get!(socket.assigns.current_scope, id))}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, form: nil, editing: nil)}

  def handle_event("validate", %{"payment_template" => attrs}, socket) do
    attrs = autofill_recipient(attrs, socket.assigns.recipients)

    changeset =
      socket.assigns.editing
      |> PaymentTemplates.change(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"payment_template" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        %PaymentTemplate{id: nil} -> PaymentTemplates.create(scope, attrs)
        template -> PaymentTemplates.update(scope, template, attrs)
      end

    case result do
      {:ok, _template} ->
        {:noreply,
         socket
         |> put_flash(:info, "Vorlage gespeichert.")
         |> assign(form: nil, editing: nil, recipients: Recipients.list(scope))
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    {:ok, _} = PaymentTemplates.delete(scope, PaymentTemplates.get!(scope, id))
    {:noreply, socket |> put_flash(:info, "Vorlage gelöscht.") |> load()}
  end

  def handle_event("open-template", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    template = PaymentTemplates.get!(scope, id)

    path =
      if Settings.get_settings(scope).send_with_double_click do
        ~p"/payments?template=#{template.id}&confirm=1"
      else
        ~p"/payments?template=#{template.id}"
      end

    {:noreply, push_navigate(socket, to: path)}
  end

  def handle_event("create-group", %{"group" => attrs}, socket) do
    case PaymentTemplates.create_group(socket.assigns.current_scope, attrs) do
      {:ok, _group} ->
        {:noreply,
         socket
         |> assign(group_form: to_form(%{"name" => ""}, as: :group))
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, group_form: to_form(changeset, as: :group))}
    end
  end

  def handle_event("delete-group", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    {:ok, _} = PaymentTemplates.delete_group(scope, PaymentTemplates.get_group!(scope, id))
    {:noreply, socket |> put_flash(:info, "Gruppe gelöscht.") |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.PaymentsLive} help_for={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>Vorlagen für wiederkehrende Überweisungen</:subtitle>
        <:actions>
          <button
            id="new-template"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            + Vorlage
          </button>
        </:actions>
      </.header>

      <.payment_tabs active={:templates} />

      <div
        :if={@form}
        id="template-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing.id, do: "Vorlage bearbeiten", else: "Neue Vorlage"}
        </h2>
        <.form for={@form} id="payment-template-form" phx-change="validate" phx-submit="save">
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input field={@form[:name]} label="Name der Vorlage" required />
            <.input
              field={@form[:group_id]}
              type="select"
              label="Gruppe"
              prompt="— ohne Gruppe —"
              options={Enum.map(@groups, &{&1.name, &1.id})}
            />
          </div>
          <.creditor_fields form={@form} recipients={@recipients} />
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:amount]}
              type="number"
              label="Betrag (€, optional)"
              step="0.01"
              min="0.01"
              class={input_class() <> " tabular-nums"}
            />
            <.input
              field={@form[:payment_type]}
              type="select"
              label="Art"
              options={payment_type_options()}
            />
          </div>
          <.input field={@form[:remittance]} label="Verwendungszweck" maxlength="140" />
          <div class="mt-3 flex gap-2">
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

      <div
        :if={@empty?}
        id="templates-empty"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Vorlagen. Lege eine Vorlage für Miete, Strom oder andere wiederkehrende
        Überweisungen an.
      </div>

      <div id="template-sections" class="space-y-6">
        <section
          :for={{group, templates} <- @sections}
          :if={group || templates != []}
          id={if group, do: "template-group-#{group.id}", else: "template-group-none"}
        >
          <div class="mb-2 flex items-center justify-between">
            <h2 class="text-sm font-medium">
              {if group, do: group.name, else: "Ohne Gruppe"}
              <span class="text-base-content/50">· {length(templates)}</span>
            </h2>
            <button
              :if={group}
              type="button"
              phx-click="delete-group"
              phx-value-id={group.id}
              data-confirm="Gruppe löschen? Die Vorlagen bleiben erhalten."
              class="text-xs text-base-content/50 transition hover:text-error"
            >
              Gruppe löschen
            </button>
          </div>
          <div class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100">
            <p :if={templates == []} class="p-3 text-xs text-base-content/50">
              Keine Vorlagen in dieser Gruppe.
            </p>
            <div
              :for={t <- templates}
              id={"template-#{t.id}"}
              phx-hook="DoubleClick"
              data-event="open-template"
              data-id={t.id}
              title="Doppelklick: Vorlage verwenden"
              class="flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50"
            >
              <div class="min-w-0 flex-1">
                <div class="truncate font-medium">{t.name}</div>
                <div class="truncate text-xs text-base-content/60">
                  {t.creditor_name} · <span class="font-mono">{t.creditor_iban}</span>
                </div>
              </div>
              <div :if={t.amount} class="font-mono text-sm tabular-nums">
                {Format.amount(t.amount)}
              </div>
              <.link
                navigate={~p"/payments?template=#{t.id}"}
                class="rounded-md border border-base-300 px-2 py-1 text-xs transition hover:bg-base-200"
              >
                Verwenden
              </.link>
              <button
                type="button"
                phx-click="edit"
                phx-value-id={t.id}
                title="Bearbeiten"
                class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
              >
                <.icon name="hero-pencil-square" class="size-4" />
              </button>
              <button
                type="button"
                phx-click="delete"
                phx-value-id={t.id}
                data-confirm="Vorlage löschen?"
                title="Löschen"
                class="rounded p-1 text-base-content/60 transition hover:bg-error/10 hover:text-error"
              >
                <.icon name="hero-trash" class="size-4" />
              </button>
            </div>
          </div>
        </section>
      </div>

      <.form
        for={@group_form}
        id="template-group-form"
        phx-submit="create-group"
        class="mt-8 flex items-start gap-2"
      >
        <div class="flex-1">
          <.input field={@group_form[:name]} placeholder="Neue Gruppe, z. B. Wohnen" />
        </div>
        <button
          type="submit"
          class="mt-0.5 rounded-md border border-base-300 px-3 py-1.5 text-sm transition hover:bg-base-200"
        >
          Gruppe anlegen
        </button>
      </.form>
    </Layouts.app>
    """
  end
end
