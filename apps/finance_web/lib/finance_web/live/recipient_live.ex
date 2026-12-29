defmodule FinanceWeb.RecipientLive do
  @moduledoc """
  The recipient list used for autocomplete in all payment forms. It fills
  itself from sent payments and templates and can be maintained here.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.Recipient
  alias Finance.Recipients

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(form: nil, editing: nil) |> load()}
  end

  defp load(socket) do
    assign(socket, recipients: Recipients.list(socket.assigns.current_scope))
  end

  defp open_form(socket, recipient) do
    assign(socket, editing: recipient, form: to_form(Recipients.change(recipient)))
  end

  @impl true
  def handle_event("new", _params, socket), do: {:noreply, open_form(socket, %Recipient{})}

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, open_form(socket, Recipients.get!(socket.assigns.current_scope, id))}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, form: nil, editing: nil)}

  def handle_event("validate", %{"recipient" => attrs}, socket) do
    changeset =
      socket.assigns.editing
      |> Recipients.change(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"recipient" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        %Recipient{id: nil} -> Recipients.create(scope, attrs)
        recipient -> Recipients.update(scope, recipient, attrs)
      end

    case result do
      {:ok, _recipient} ->
        {:noreply,
         socket
         |> put_flash(:info, "Empfänger gespeichert.")
         |> assign(form: nil, editing: nil)
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    {:ok, _} = Recipients.delete(scope, Recipients.get!(scope, id))
    {:noreply, socket |> put_flash(:info, "Empfänger gelöscht.") |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.PaymentsLive} help_for={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>Gespeicherte Empfänger für die Auto-Vervollständigung</:subtitle>
        <:actions>
          <button
            id="new-recipient"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            + Empfänger
          </button>
        </:actions>
      </.header>

      <.payment_tabs active={:recipients} />

      <div :if={@form} class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <.form for={@form} id="recipient-form" phx-change="validate" phx-submit="save">
          <.input field={@form[:name]} label="Name" required />
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input field={@form[:iban]} label="IBAN" class={input_class() <> " font-mono"} required />
            <.input field={@form[:bic]} label="BIC (optional)" class={input_class() <> " font-mono"} />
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
        :if={@recipients == []}
        id="recipients-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Empfänger. Sie werden beim Senden von Überweisungen und beim Anlegen
        von Vorlagen automatisch gemerkt.
      </div>

      <div
        :if={@recipients != []}
        id="recipients"
        class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100"
      >
        <div
          :for={r <- @recipients}
          id={"recipient-#{r.id}"}
          class="flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50"
        >
          <div class="min-w-0 flex-1">
            <div class="truncate font-medium">{r.name}</div>
            <div class="truncate font-mono text-xs text-base-content/60">
              {r.iban}<span :if={r.bic}> · {r.bic}</span>
            </div>
          </div>
          <button
            type="button"
            phx-click="edit"
            phx-value-id={r.id}
            title="Bearbeiten"
            class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-pencil-square" class="size-4" />
          </button>
          <button
            type="button"
            phx-click="delete"
            phx-value-id={r.id}
            data-confirm="Empfänger löschen?"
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
