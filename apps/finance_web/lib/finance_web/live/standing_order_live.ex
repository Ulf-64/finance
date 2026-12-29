defmodule FinanceWeb.StandingOrderLive do
  @moduledoc """
  Standing orders and the payments they will produce.

  Local orders put a draft into the outbox on their due date
  (`Finance.Payments.StandingOrderWorker`); the user still sends and approves
  it. Orders read from the bank via FinTS are executed by the bank and only
  shown here.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.Payments
  alias Finance.Payments.StandingOrder
  alias Finance.Recipients
  alias Finance.StandingOrders

  # Planned payments are previewed for this many months.
  @horizon_months 3

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(form: nil, editing: nil)
     |> assign(accounts: Payments.list_payable_accounts(scope))
     |> assign(recipients: Recipients.list(scope), horizon_months: @horizon_months)
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    until = Date.shift(Date.utc_today(), month: @horizon_months)

    assign(socket,
      orders: StandingOrders.list(scope),
      planned: StandingOrders.planned(scope, until)
    )
  end

  defp open_form(socket, order, attrs \\ %{}) do
    assign(socket, editing: order, form: to_form(StandingOrders.change(order, attrs)))
  end

  @impl true
  def handle_event("new", _params, socket) do
    defaults = %{
      "next_due_on" => Date.shift(Date.utc_today(), day: 1),
      "account_id" => if(match?([_], socket.assigns.accounts), do: hd(socket.assigns.accounts).id)
    }

    {:noreply, open_form(socket, %StandingOrder{}, defaults)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, open_form(socket, StandingOrders.get!(socket.assigns.current_scope, id))}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, form: nil, editing: nil)}

  def handle_event("validate", %{"standing_order" => attrs}, socket) do
    attrs = autofill_recipient(attrs, socket.assigns.recipients)

    changeset =
      socket.assigns.editing
      |> StandingOrders.change(attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"standing_order" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        %StandingOrder{id: nil} -> StandingOrders.create(scope, attrs)
        order -> StandingOrders.update(scope, order, attrs)
      end

    case result do
      {:ok, _order} ->
        {:noreply,
         socket
         |> put_flash(:info, "Dauerauftrag gespeichert.")
         |> assign(form: nil, editing: nil)
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, :account_not_found} ->
        {:noreply, put_flash(socket, :error, "Konto nicht gefunden.")}
    end
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    order = StandingOrders.get!(scope, id)
    {:ok, _} = StandingOrders.update(scope, order, %{"active" => not order.active})
    {:noreply, load(socket)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    {:ok, _} = StandingOrders.delete(scope, StandingOrders.get!(scope, id))
    {:noreply, socket |> put_flash(:info, "Dauerauftrag gelöscht.") |> load()}
  end

  defp interval_options do
    Enum.map(StandingOrder.intervals(), &{StandingOrder.interval_label(&1), &1})
  end

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.PaymentsLive} help_for={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>Daueraufträge und geplante Zahlungen</:subtitle>
        <:actions>
          <button
            :if={@accounts != []}
            id="new-standing-order"
            type="button"
            phx-click="new"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            + Dauerauftrag
          </button>
        </:actions>
      </.header>

      <.payment_tabs active={:standing_orders} />

      <div class="mb-6 rounded-lg border border-base-300 bg-base-200/40 p-4 text-sm text-base-content/70">
        <.icon name="hero-information-circle" class="size-4 align-text-bottom" />
        Hier angelegte Daueraufträge werden nicht bei der Bank eingerichtet. Am Fälligkeitstag
        liegt die Überweisung als Entwurf im Ausgangskorb und wird nach deiner Freigabe
        ausgeführt. Daueraufträge mit dem Hinweis „Bank“ werden beim FinTS-Abruf von der Bank
        übernommen, dort ausgeführt und können nur in deinem Online-Banking geändert werden.
      </div>

      <div
        :if={@form}
        id="standing-order-form-panel"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing.id, do: "Dauerauftrag bearbeiten", else: "Neuer Dauerauftrag"}
        </h2>
        <.form for={@form} id="standing-order-form" phx-change="validate" phx-submit="save">
          <.input
            field={@form[:account_id]}
            type="select"
            label="Auftraggeberkonto"
            prompt="— Konto wählen —"
            options={account_options(@accounts)}
          />
          <.creditor_fields form={@form} recipients={@recipients} />
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:amount]}
              type="number"
              label="Betrag (€)"
              step="0.01"
              min="0.01"
              class={input_class() <> " tabular-nums"}
              required
            />
            <.input
              field={@form[:payment_type]}
              type="select"
              label="Art"
              options={payment_type_options()}
            />
          </div>
          <.input field={@form[:remittance]} label="Verwendungszweck" maxlength="140" />
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-3">
            <.input
              field={@form[:interval]}
              type="select"
              label="Rhythmus"
              options={interval_options()}
            />
            <.input field={@form[:next_due_on]} type="date" label="Nächste Ausführung" required />
            <.input field={@form[:end_on]} type="date" label="Letzte Ausführung (optional)" />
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
        :if={@orders == []}
        id="standing-orders-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Daueraufträge.
      </div>

      <div
        :if={@orders != []}
        id="standing-orders"
        class="mb-8 divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100"
      >
        <div
          :for={o <- @orders}
          id={"standing-order-#{o.id}"}
          class={[
            "flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50",
            not o.active && "opacity-60"
          ]}
        >
          <div class="min-w-0 flex-1">
            <div class="flex items-center gap-2">
              <span class="truncate font-medium">{o.creditor_name}</span>
              <span
                :if={StandingOrder.bank?(o)}
                id={"standing-order-#{o.id}-bank"}
                title="Von der Bank abgerufen, wird dort ausgeführt"
                class="shrink-0 rounded bg-base-200 px-1.5 py-0.5 text-[10px] font-medium uppercase tracking-wide text-base-content/60"
              >
                Bank
              </span>
            </div>
            <div class="truncate text-xs text-base-content/60">
              {StandingOrder.interval_label(o.interval)}
              <span :if={o.active}>· nächste Ausführung {format_date(o.next_due_on)}</span>
              <span :if={not o.active}>· pausiert</span>
              <span :if={o.end_on}>· bis {format_date(o.end_on)}</span>
              <span :if={o.account}>· {o.account.name}</span>
            </div>
          </div>
          <div class="font-mono text-sm tabular-nums">{Format.amount(o.amount)}</div>
          <button
            :if={not StandingOrder.bank?(o)}
            type="button"
            phx-click="toggle"
            phx-value-id={o.id}
            class="rounded-md border border-base-300 px-2 py-1 text-xs transition hover:bg-base-200"
          >
            {if o.active, do: "Pausieren", else: "Aktivieren"}
          </button>
          <button
            :if={not StandingOrder.bank?(o)}
            type="button"
            phx-click="edit"
            phx-value-id={o.id}
            title="Bearbeiten"
            class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-pencil-square" class="size-4" />
          </button>
          <button
            :if={not StandingOrder.bank?(o)}
            type="button"
            phx-click="delete"
            phx-value-id={o.id}
            data-confirm="Dauerauftrag löschen?"
            title="Löschen"
            class="rounded p-1 text-base-content/60 transition hover:bg-error/10 hover:text-error"
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </div>
      </div>

      <section :if={@planned != []} id="planned-payments">
        <h2 class="mb-2 text-sm font-medium">
          Geplante Zahlungen
          <span class="text-base-content/50">· nächste {@horizon_months} Monate</span>
        </h2>
        <div class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100">
          <div
            :for={p <- @planned}
            id={"planned-#{p.order.id}-#{Date.to_iso8601(p.date)}"}
            class="flex items-center gap-3 px-3 py-2 text-sm"
          >
            <div class="w-24 shrink-0 tabular-nums text-base-content/60">{format_date(p.date)}</div>
            <div class="min-w-0 flex-1 truncate">{p.order.creditor_name}</div>
            <div class="font-mono tabular-nums">{Format.amount(Decimal.negate(p.order.amount))}</div>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
