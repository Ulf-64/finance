defmodule FinanceWeb.MandateLive do
  @moduledoc """
  SEPA direct debit mandates with the user as creditor.

  The mandate list is the master data for collections and pain.008 imports.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.DirectDebits
  alias Finance.DirectDebits.Mandate

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(form: nil, editing: nil) |> load()}
  end

  defp load(socket) do
    assign(socket, mandates: DirectDebits.list_mandates(socket.assigns.current_scope))
  end

  defp open_form(socket, mandate) do
    assign(socket,
      editing: mandate,
      form: to_form(DirectDebits.change_mandate(mandate))
    )
  end

  @impl true
  def handle_event("new", _params, socket), do: {:noreply, open_form(socket, %Mandate{})}

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, open_form(socket, DirectDebits.get_mandate!(socket.assigns.current_scope, id))}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, form: nil, editing: nil)}

  def handle_event("validate", %{"mandate" => attrs}, socket) do
    changeset =
      socket.assigns.editing
      |> DirectDebits.change_mandate(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"mandate" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        %Mandate{id: nil} -> DirectDebits.create_mandate(scope, attrs)
        mandate -> DirectDebits.update_mandate(scope, mandate, attrs)
      end

    case result do
      {:ok, _mandate} ->
        {:noreply,
         socket
         |> put_flash(:info, "Mandat gespeichert.")
         |> assign(form: nil, editing: nil)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    {:ok, _mandate} = DirectDebits.delete_mandate(scope, DirectDebits.get_mandate!(scope, id))
    {:noreply, socket |> put_flash(:info, "Mandat gelöscht.") |> load()}
  end

  defp sequence_options do
    [
      {"Erstlastschrift (FRST)", "FRST"},
      {"Folgelastschrift (RCUR)", "RCUR"},
      {"Letzte Lastschrift (FNAL)", "FNAL"},
      {"Einmallastschrift (OOFF)", "OOFF"}
    ]
  end

  defp instrument_options do
    [{"SEPA Core (CORE)", "CORE"}, {"SEPA B2B (B2B)", "B2B"}]
  end

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.PaymentsLive} help_for={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>Lastschriftmandate, mit denen du selbst Geld einziehst</:subtitle>
        <:actions>
          <button
            id="new-mandate"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            + Mandat
          </button>
        </:actions>
      </.header>

      <.payment_tabs active={:mandates} />

      <div :if={@form} class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-3 text-sm font-medium">
          {if @editing.id, do: "Mandat bearbeiten", else: "Neues Mandat"}
        </h2>

        <.form for={@form} id="mandate-form" phx-change="validate" phx-submit="save">
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:creditor_id]}
              label="Gläubiger-ID"
              placeholder="DE98ZZZ09999999999"
              class={input_class() <> " font-mono"}
              required
            />
            <.input
              field={@form[:mandate_reference]}
              label="Mandatsreferenz"
              class={input_class() <> " font-mono"}
              required
            />
          </div>

          <.input field={@form[:debtor_name]} label="Zahlungspflichtiger" required />

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:debtor_iban]}
              label="IBAN des Zahlungspflichtigen"
              class={input_class() <> " font-mono"}
              required
            />
            <.input
              field={@form[:debtor_bic]}
              label="BIC (optional)"
              class={input_class() <> " font-mono"}
            />
          </div>

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:mandate_date]}
              type="date"
              label="Mandat erteilt am"
              required
            />
            <.input
              field={@form[:sequence_type]}
              type="select"
              label="Sequenz"
              options={sequence_options()}
            />
          </div>

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:local_instrument]}
              type="select"
              label="Verfahren"
              options={instrument_options()}
            />
            <.input field={@form[:active]} type="checkbox" label="Aktiv" />
          </div>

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
        :if={@mandates == []}
        id="mandates-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Mandate. Mandate entstehen hier manuell oder durch den Import
        einer pain.008-Datei unter „Lastschriften“.
      </div>

      <div
        :if={@mandates != []}
        id="mandates"
        class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100"
      >
        <div
          :for={m <- @mandates}
          id={"mandate-#{m.id}"}
          class="flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50"
        >
          <div class="min-w-0 flex-1">
            <div class="truncate font-medium">
              {m.debtor_name}
              <span
                :if={not m.active}
                class="ml-1 rounded-full bg-base-200 px-2 py-0.5 text-xs font-normal text-base-content/70"
              >
                inaktiv
              </span>
            </div>
            <div class="truncate font-mono text-xs text-base-content/60">
              {m.debtor_iban} · Mandat {m.mandate_reference}
            </div>
            <div class="text-xs text-base-content/50">
              Gläubiger-ID {m.creditor_id} · {m.local_instrument} · {m.sequence_type}
              <span :if={m.mandate_date}>· erteilt {format_date(m.mandate_date)}</span>
            </div>
          </div>
          <button
            type="button"
            phx-click="edit"
            phx-value-id={m.id}
            title="Bearbeiten"
            class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-pencil-square" class="size-4" />
          </button>
          <button
            type="button"
            phx-click="delete"
            phx-value-id={m.id}
            data-confirm="Mandat löschen? Bereits exportierte Lastschriften bleiben erhalten."
            title="Löschen"
            class="rounded p-1 text-base-content/60 transition hover:bg-error/10 hover:text-error"
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
