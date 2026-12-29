defmodule FinanceWeb.MatchLive do
  @moduledoc """
  Review surface for `Finance.Transactions.MatchDetector`:

    * duplicates — the same amount booked twice within three days
    * refunds — an incoming payment that pays back an earlier expense

  Confirming or dismissing a pair is the only thing stored; the candidates
  themselves are recomputed from the bookings on every visit.
  """
  use FinanceWeb, :live_view

  alias Finance.Transactions

  @impl true
  def mount(_params, _session, socket) do
    {:ok, load(socket)}
  end

  @impl true
  def handle_event("confirm", params, socket) do
    case Transactions.confirm_match(socket.assigns.current_scope, params) do
      {:ok, _match} ->
        {:noreply, socket |> load() |> put_flash(:info, "Zuordnung gespeichert.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Zuordnung konnte nicht gespeichert werden.")}
    end
  end

  def handle_event("dismiss", params, socket) do
    case Transactions.dismiss_match(socket.assigns.current_scope, params) do
      {:ok, _match} ->
        {:noreply, socket |> load() |> put_flash(:info, "Vorschlag ignoriert.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Vorschlag konnte nicht gespeichert werden.")}
    end
  end

  def handle_event("undo", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id),
         :ok <- Transactions.undo_match(socket.assigns.current_scope, id) do
      {:noreply, socket |> load() |> put_flash(:info, "Zuordnung aufgehoben.")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Zuordnung konnte nicht aufgehoben werden.")}
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    candidates = Transactions.list_match_candidates(scope)

    socket
    |> assign(:duplicates, candidates.duplicates)
    |> assign(:refunds, candidates.refunds)
    |> assign(:confirmed, Transactions.list_confirmed_matches(scope))
  end

  defp counterparty(transaction) do
    transaction.payee || transaction.payer || "Unbekannt"
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp kind_label("duplicate"), do: "Dublette"
  defp kind_label("refund"), do: "Erstattung"
  defp kind_label(_), do: "Zuordnung"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Abgleich
        <:subtitle>Doppelbuchungen und Erstattungen zuordnen</:subtitle>
        <:actions>
          <.link
            navigate={~p"/transactions"}
            class="inline-flex h-9 items-center gap-1.5 rounded-lg border border-base-300 bg-base-100 px-3 text-sm font-medium text-base-content/80 shadow-sm transition-colors hover:bg-base-200"
          >
            <.icon name="hero-list-bullet-mini" class="size-4" /> Transaktionen
          </.link>
        </:actions>
      </.header>

      <p
        :if={@duplicates == [] and @refunds == []}
        id="match-empty"
        class="surface-panel px-6 py-10 text-center text-[13px] text-muted"
      >
        Keine offenen Dubletten oder Erstattungen gefunden.
      </p>

      <section :if={@duplicates != []} id="duplicates" class="surface-panel px-6 py-5">
        <.section_title icon="hero-document-duplicate" color="#ff9f0a" count={length(@duplicates)}>
          Dubletten
        </.section_title>
        <ul class="mt-2 divide-y divide-[var(--border-faint)]">
          <li :for={candidate <- @duplicates} class="py-4">
            <.pair
              transaction={candidate.transaction}
              match={candidate.match}
              note={"#{candidate.day_gap} #{ngettext("Tag", "Tage", candidate.day_gap)} Abstand"}
            />
            <div class="mt-3 flex gap-2 pl-5">
              <.match_button
                event="confirm"
                candidate={candidate}
                label="Als Dublette zuordnen"
                variant="primary"
              />
              <.match_button event="dismiss" candidate={candidate} label="Ignorieren" />
            </div>
          </li>
        </ul>
      </section>

      <section :if={@refunds != []} id="refunds" class="surface-panel px-6 py-5">
        <.section_title icon="hero-arrow-uturn-left" color="#30d158" count={length(@refunds)}>
          Erstattungen
        </.section_title>
        <ul class="mt-2 divide-y divide-[var(--border-faint)]">
          <li :for={candidate <- @refunds} class="py-4">
            <.pair
              transaction={candidate.transaction}
              match={candidate.match}
              note={"#{candidate.day_gap} #{ngettext("Tag", "Tage", candidate.day_gap)} später"}
            />
            <div class="mt-3 flex gap-2 pl-5">
              <.match_button
                event="confirm"
                candidate={candidate}
                label="Als Erstattung zuordnen"
                variant="primary"
              />
              <.match_button event="dismiss" candidate={candidate} label="Ignorieren" />
            </div>
          </li>
        </ul>
      </section>

      <section :if={@confirmed != []} id="confirmed-matches" class="surface-panel px-6 py-5">
        <.section_title icon="hero-check-circle" color="#0a84ff" count={length(@confirmed)}>
          Bestätigte Zuordnungen
        </.section_title>
        <ul class="mt-2 divide-y divide-[var(--border-faint)]">
          <li :for={match <- @confirmed} class="flex items-start gap-4 py-4">
            <div class="min-w-0 flex-1">
              <.pair transaction={match.transaction} match={match.matched_transaction} />
            </div>
            <span class="shrink-0 rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] text-muted">
              {kind_label(match.kind)}
            </span>
            <button
              id={"undo-match-#{match.id}"}
              type="button"
              phx-click="undo"
              phx-value-id={match.id}
              class="shrink-0 rounded-full px-2.5 py-1 text-xs text-muted transition hover:bg-[var(--negative-soft)] hover:text-[var(--negative)]"
            >
              aufheben
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :icon, :string, required: true
  attr :color, :string, required: true
  attr :count, :integer, required: true
  slot :inner_block, required: true

  defp section_title(assigns) do
    ~H"""
    <h2 class="flex items-center gap-2.5 text-[15px] font-semibold tracking-tight text-strong">
      <span
        class="grid size-7 place-items-center rounded-lg"
        style={"background: color-mix(in srgb, #{@color} 15%, transparent); color: #{@color}"}
      >
        <.icon name={@icon} class="size-4" />
      </span>
      {render_slot(@inner_block)}
      <span class="text-[13px] font-normal text-muted">{@count}</span>
    </h2>
    """
  end

  # Two bookings joined by a thin line on the left: the pair is one decision.
  attr :transaction, :map, required: true
  attr :match, :map, required: true
  attr :note, :string, default: nil

  defp pair(assigns) do
    ~H"""
    <div class="relative space-y-2 pl-5">
      <span
        class="absolute bottom-3 left-1.5 top-3 w-px bg-[var(--border-strong)]"
        aria-hidden="true"
      />
      <.booking_row transaction={@transaction} />
      <.booking_row transaction={@match} />
      <p :if={@note} class="text-xs text-muted">{@note}</p>
    </div>
    """
  end

  attr :transaction, :map, required: true

  defp booking_row(assigns) do
    ~H"""
    <div class="relative flex items-baseline justify-between gap-3 text-[13px]">
      <span
        class="absolute -left-[1.1rem] top-1.5 size-2 rounded-full border-2 border-[var(--bg-elevated)] bg-[var(--text-muted)]"
        aria-hidden="true"
      />
      <div class="min-w-0">
        <span class="font-medium text-strong">{counterparty(@transaction)}</span>
        <div class="truncate text-xs text-muted">
          {format_date(@transaction.booking_date)} · {@transaction.purpose}
        </div>
      </div>
      <span class={[
        "whitespace-nowrap font-medium tabular-nums",
        if(Decimal.negative?(@transaction.amount),
          do: "text-strong",
          else: "text-[var(--positive)]"
        )
      ]}>
        {Format.signed_amount(@transaction.amount, Map.get(@transaction, :currency))}
      </span>
    </div>
    """
  end

  attr :event, :string, required: true
  attr :candidate, :map, required: true
  attr :label, :string, required: true
  attr :variant, :string, default: "soft", values: ~w(primary soft)

  defp match_button(assigns) do
    ~H"""
    <button
      id={"#{@event}-#{@candidate.kind}-#{@candidate.transaction.id}-#{@candidate.match.id}"}
      type="button"
      phx-click={@event}
      phx-value-transaction_id={@candidate.transaction.id}
      phx-value-matched_transaction_id={@candidate.match.id}
      phx-value-kind={Atom.to_string(@candidate.kind)}
      class={[
        "cursor-pointer rounded-full px-3 py-1 text-xs font-medium transition active:scale-[0.98]",
        if(@variant == "primary",
          do: "bg-[var(--accent)] text-[var(--accent-fg)] hover:bg-[var(--accent-hover)]",
          else: "bg-[var(--bg-soft)] text-strong hover:bg-[var(--border-strong)]"
        )
      ]}
    >
      {@label}
    </button>
    """
  end
end
