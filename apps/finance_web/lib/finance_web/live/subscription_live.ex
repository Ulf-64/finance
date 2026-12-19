defmodule FinanceWeb.SubscriptionLive do
  use FinanceWeb, :live_view

  alias Finance.Transactions

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Transactions.subscribe(socket.assigns.current_scope)

    {:ok, load_subscriptions(socket)}
  end

  @impl true
  def handle_info({:transactions_imported, _count}, socket),
    do: {:noreply, load_subscriptions(socket)}

  def handle_info({:transactions_bulk_updated, _count}, socket),
    do: {:noreply, load_subscriptions(socket)}

  # transaction_updated fires very frequently during async classification;
  # re-detecting on every single event would burn CPU. Subscriptions change
  # rarely — recomputing on imports/bulk-updates is enough.
  def handle_info({:transaction_updated, _}, socket), do: {:noreply, socket}

  @impl true
  def handle_event("dismiss", %{"counterparty" => cp}, socket) do
    {:ok, _} = Transactions.dismiss_subscription(socket.assigns.current_scope, cp)

    {:noreply,
     socket
     |> load_subscriptions()
     |> put_flash(:info, ~s|„#{cp}" wird nicht mehr erkannt.|)}
  end

  def handle_event("restore", %{"counterparty" => cp}, socket) do
    :ok = Transactions.restore_subscription(socket.assigns.current_scope, cp)

    {:noreply,
     socket
     |> load_subscriptions()
     |> put_flash(:info, ~s|„#{cp}" wird wieder erkannt.|)}
  end

  # If the latest imported booking is more than this many days behind today,
  # surface a hint — otherwise users wonder why active subs look cancelled.
  @stale_data_threshold_days 14

  defp load_subscriptions(socket) do
    scope = socket.assigns.current_scope
    subs = Transactions.detect_subscriptions(scope)
    {active, cancelled} = Enum.split_with(subs, &(&1.status == :active))
    dismissed = Transactions.list_dismissed_subscriptions(scope)
    data_stale = compute_data_stale(scope)

    # Monthly totals consider only active subs — cancelled ones don't
    # cost (or earn) anything going forward.
    {expense_active, income_active} = Enum.split_with(active, &(&1.direction == :expense))

    monthly_expenses =
      Enum.reduce(expense_active, Decimal.new(0), fn s, acc ->
        Decimal.add(acc, Decimal.abs(s.monthly_equivalent))
      end)

    monthly_income =
      Enum.reduce(income_active, Decimal.new(0), fn s, acc ->
        Decimal.add(acc, s.monthly_equivalent)
      end)

    monthly_net = Decimal.sub(monthly_income, monthly_expenses)

    # Cancelled income surfaces in the UI separately. A cancelled Netflix
    # is boring, a cancelled salary/pension is "your data is stale or
    # something is wrong" — worth highlighting so the user notices.
    cancelled_income = Enum.filter(cancelled, &(&1.direction == :income))

    cancelled_income_monthly =
      Enum.reduce(cancelled_income, Decimal.new(0), fn s, acc ->
        Decimal.add(acc, s.monthly_equivalent)
      end)

    socket
    |> assign(:subscriptions, subs)
    |> assign(:active_subscriptions, active)
    |> assign(:cancelled_subscriptions, cancelled)
    |> assign(:cancelled_income, cancelled_income)
    |> assign(:cancelled_income_monthly, cancelled_income_monthly)
    |> assign(:dismissed_subscriptions, dismissed)
    |> assign(:data_stale, data_stale)
    |> assign(:monthly_expenses, monthly_expenses)
    |> assign(:monthly_income, monthly_income)
    |> assign(:monthly_net, monthly_net)
  end

  # Returns `nil` when data is fresh, or `%{latest_date, days_behind}` when
  # the gap to today exceeds the threshold. Used to render the hint banner.
  defp compute_data_stale(scope) do
    case Transactions.latest_booking_date(scope) do
      nil ->
        nil

      %Date{} = latest ->
        days_behind = Date.diff(Date.utc_today(), latest)

        if days_behind > @stale_data_threshold_days do
          %{latest_date: latest, days_behind: days_behind}
        end
    end
  end

  defp format_date(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")

  # Compact list of cancelled-income subs for the summary-hint's tooltip,
  # e.g. "Renten Service · zuletzt 31.03.2026". Helps the user identify
  # which sub triggered the warning without expanding the cancelled section.
  defp cancelled_income_titles(subs) do
    Enum.map_join(subs, "\n", fn s ->
      "#{s.counterparty} · zuletzt #{format_date(s.last_seen)}"
    end)
  end

  # Self-transfer subs label themselves "Eigenkonto · 2400" — a synthetic
  # string that doesn't appear anywhere in the transaction text. The click-
  # through must filter by IBAN instead so it actually finds the bookings.
  defp search_term(%{iban: iban}) when is_binary(iban) and iban != "", do: iban
  defp search_term(%{counterparty: cp}), do: cp

  defp cadence_label(:biweekly), do: "Alle 2 Wochen"
  defp cadence_label(:monthly), do: "Monatlich"
  defp cadence_label(:quarterly), do: "Quartalsweise"
  defp cadence_label(:semi_annual), do: "Halbjährlich"
  defp cadence_label(:annual), do: "Jährlich"

  defp stability_label(:very_stable, _), do: "Sehr stabil"
  defp stability_label(:stable, variance), do: "Stabil (±#{round_pct(variance)}%)"
  defp stability_label(:variable, variance), do: "Schwankend (±#{round_pct(variance)}%)"

  defp round_pct(variance) when is_float(variance), do: Float.round(variance, 1)

  # Only money coming in is coloured; spending stays neutral.
  defp amount_class(:income), do: "text-[var(--positive)]"
  defp amount_class(:expense), do: "text-strong"

  defp price_delta_label(delta) when delta > 0, do: "+#{round(delta)} %"
  defp price_delta_label(delta), do: "#{round(delta)} %"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Abos
        <:subtitle>Automatisch erkannte wiederkehrende Buchungen</:subtitle>
      </.header>

      <%!-- Stale-data hint: surfaces when the latest imported booking is
            substantially behind wall-clock today. Without this, users see
            active subscriptions marked "Gekündigt" and wonder why. The
            status calculation is anchored on the import-state, not today. --%>
      <div
        :if={@data_stale}
        id="stale-data-hint"
        class="flex items-start gap-3 rounded-2xl bg-[var(--bg-elevated)] px-4 py-3 text-[13px] text-strong shadow-[var(--card-shadow)]"
      >
        <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-[var(--accent-soft)] text-[var(--accent)]">
          <.icon name="hero-information-circle" class="size-4" />
        </span>
        <span>
          Letzte importierte Buchung: <strong>{format_date(@data_stale.latest_date)}</strong>
          (vor {@data_stale.days_behind} Tagen).
          <span class="text-muted">
            Status-Berechnung („aktiv" vs. „gekündigt") basiert auf diesem Datum — wenn du neuere
            Daten importierst, können sich aktuell als gekündigt markierte Abos automatisch reaktivieren.
          </span>
        </span>
      </div>

      <%!-- Summary: the monthly picture of everything recurring. --%>
      <section id="subscription-summary" class="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <p class="col-span-full px-1 text-xs font-medium text-muted">
          {length(@subscriptions)} {ngettext(
            "wiederkehrende Buchung erkannt",
            "wiederkehrende Buchungen erkannt",
            length(@subscriptions)
          )}
        </p>
        <div class="surface-panel p-5">
          <div class="text-xs font-medium text-muted">Monatliche Ausgaben</div>
          <div class="mt-1.5 text-2xl font-semibold tracking-tight tabular-nums text-strong">
            −{Format.amount(@monthly_expenses)}
          </div>
        </div>
        <div class="surface-panel p-5">
          <div class="text-xs font-medium text-muted">Monatliche Einnahmen</div>
          <div class="mt-1.5 text-2xl font-semibold tracking-tight tabular-nums text-[var(--positive)]">
            +{Format.amount(@monthly_income)}
          </div>
          <div
            :if={@cancelled_income != []}
            id="cancelled-income-hint"
            class="mt-1.5 text-xs leading-tight text-warning"
            title={cancelled_income_titles(@cancelled_income)}
          >
            {length(@cancelled_income)} {ngettext(
              "Einnahme",
              "Einnahmen",
              length(@cancelled_income)
            )} überfällig
            (+{Format.amount(@cancelled_income_monthly)}/Mo)
          </div>
        </div>
        <div class="surface-panel p-5">
          <div class="text-xs font-medium text-muted">Netto pro Monat</div>
          <div class={[
            "mt-1.5 text-2xl font-semibold tracking-tight tabular-nums",
            if(Decimal.negative?(@monthly_net), do: "text-[var(--negative)]", else: "text-strong")
          ]}>
            {Format.signed_amount(@monthly_net)}
          </div>
        </div>
      </section>

      <p
        :if={@subscriptions == []}
        id="subscriptions-empty"
        class="surface-panel px-6 py-10 text-center text-[13px] text-muted"
      >
        Noch keine wiederkehrenden Buchungen erkannt. Mindestens 2–3 Buchungen pro Empfänger in
        einem stabilen Rhythmus werden benötigt.
      </p>

      <%!-- Active subscriptions: the main list users care about day-to-day. --%>
      <section
        :if={@active_subscriptions != []}
        id="subscriptions-active"
        class="surface-panel divide-y divide-[var(--border-faint)] px-2"
      >
        <.subscription_row :for={sub <- @active_subscriptions} sub={sub} />
      </section>

      <%!-- Cancelled / inactive subscriptions: collapsed by default, dimmed
            so they don't distract from active items. Shown when the detector
            classified them as cancelled (no booking for > 1.5× their cadence). --%>
      <details
        :if={@cancelled_subscriptions != []}
        id="subscriptions-cancelled"
        open={@cancelled_income != []}
        class="surface-panel group/details px-2"
      >
        <summary class={summary_class()}>
          <.icon
            name="hero-chevron-right-mini"
            class="size-4 text-muted transition-transform group-open/details:rotate-90"
          />
          {length(@cancelled_subscriptions)} {ngettext(
            "gekündigte / inaktive Buchung",
            "gekündigte / inaktive Buchungen",
            length(@cancelled_subscriptions)
          )} anzeigen
        </summary>
        <div class="divide-y divide-[var(--border-faint)] border-t border-[var(--border-faint)] opacity-70">
          <.subscription_row :for={sub <- @cancelled_subscriptions} sub={sub} cancelled />
        </div>
      </details>

      <%!-- Dismissed (manually verworfen) — collapsible section showing the
            ignore-list. User can restore individual entries from here. --%>
      <details
        :if={@dismissed_subscriptions != []}
        id="subscriptions-dismissed"
        class="surface-panel group/details px-2"
      >
        <summary class={summary_class()}>
          <.icon
            name="hero-chevron-right-mini"
            class="size-4 text-muted transition-transform group-open/details:rotate-90"
          />
          {length(@dismissed_subscriptions)} {ngettext(
            "verworfene Buchung",
            "verworfene Buchungen",
            length(@dismissed_subscriptions)
          )} anzeigen
        </summary>
        <ul class="divide-y divide-[var(--border-faint)] border-t border-[var(--border-faint)] px-3 text-[13px]">
          <li
            :for={d <- @dismissed_subscriptions}
            id={"dismissed-#{:erlang.phash2(d.counterparty)}"}
            class="flex items-center justify-between gap-3 py-2.5"
          >
            <span class="truncate text-strong">{d.counterparty}</span>
            <button
              type="button"
              phx-click="restore"
              phx-value-counterparty={d.counterparty}
              class="text-xs font-medium text-[var(--accent)] hover:underline"
            >
              wiederherstellen
            </button>
          </li>
        </ul>
      </details>
    </Layouts.app>
    """
  end

  attr :sub, :map, required: true
  attr :cancelled, :boolean, default: false

  defp subscription_row(assigns) do
    ~H"""
    <div
      id={"sub-#{:erlang.phash2(@sub.counterparty)}"}
      class="group/row flex flex-wrap items-center gap-x-3 gap-y-1 rounded-xl px-3 py-3 transition-colors hover:bg-[var(--bg-base)] lg:flex-nowrap"
    >
      <span
        class="merchant-avatar grid size-9 shrink-0 place-items-center rounded-lg text-xs font-semibold"
        style={"--merchant-hue: #{FinanceWeb.MerchantIcon.hue(@sub.counterparty)}"}
        aria-hidden="true"
      >
        {FinanceWeb.MerchantIcon.initials(@sub.counterparty)}
      </span>

      <div class="min-w-0 flex-1">
        <div class="flex flex-wrap items-center gap-2">
          <.link
            patch={~p"/transactions?q=#{search_term(@sub)}"}
            class="truncate text-[13.5px] font-medium text-strong hover:text-[var(--accent)]"
          >
            {@sub.counterparty}
          </.link>
          <span
            :if={@cancelled}
            class="shrink-0 rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] text-muted"
          >
            Gekündigt
          </span>
          <span
            :if={@sub.price_anomaly}
            class="inline-flex shrink-0 items-center gap-1 rounded-md bg-warning/15 px-1.5 py-0.5 text-[11px] font-medium text-warning"
          >
            <.icon name="hero-arrow-trending-up-mini" class="size-3" />
            Preisänderung auf {Format.signed_amount(@sub.price_anomaly.to)} ({price_delta_label(
              @sub.price_anomaly.delta_pct
            )})
          </span>
        </div>
        <div class="mt-0.5 flex flex-wrap items-center gap-x-1.5 text-xs text-muted">
          <span>{cadence_label(@sub.cadence)}</span>
          <span>·</span>
          <span>{@sub.occurrences} {ngettext("Buchung", "Buchungen", @sub.occurrences)}</span>
          <span>·</span>
          <span>zuletzt {format_date(@sub.last_seen)}</span>
          <span>·</span>
          <span :if={not @cancelled}>Nächste ~ {format_date(@sub.next_expected)}</span>
          <span :if={@cancelled}>Erwartet war {format_date(@sub.next_expected)}</span>
        </div>
        <div class="mt-0.5 inline-flex items-center gap-1.5 text-xs text-muted">
          <span class={["size-1.5 rounded-full", stability_dot(@sub.stability)]} />
          {stability_label(@sub.stability, @sub.amount_variance_pct)}
        </div>
      </div>

      <%!-- Own line on narrow screens, so the name and details keep their width. --%>
      <div class="order-last basis-full pl-10 lg:order-none lg:basis-auto lg:pl-0">
        <button
          type="button"
          phx-click="dismiss"
          phx-value-counterparty={@sub.counterparty}
          data-confirm={"„#{@sub.counterparty}\" als Subscription verwerfen?"}
          title="Diese Subscription verwerfen — wird in Zukunft nicht mehr erkannt"
          class={[
            "rounded-full px-2.5 py-1 text-xs text-muted transition",
            "hover:bg-[var(--negative-soft)] hover:text-[var(--negative)]",
            "lg:opacity-0 lg:group-hover/row:opacity-100 lg:focus:opacity-100"
          ]}
        >
          verwerfen
        </button>
      </div>

      <%!-- The booking amount leads: it's the figure that shows up on the
            bank statement, and for anything but a monthly cadence the
            normalized value matches nothing the user can look up. The
            monthly equivalent stays as secondary context — it's what the
            totals at the top of the page are built from — and is dropped
            for monthly subs, where it's the same number twice. --%>
      <div class="shrink-0 text-right lg:w-32">
        <div class={[
          "whitespace-nowrap text-[13.5px] font-medium tabular-nums",
          amount_class(@sub.direction),
          @cancelled && "line-through decoration-[var(--text-muted)]"
        ]}>
          {Format.signed_amount(@sub.median_amount)}
        </div>
        <div class="text-[11px] text-muted">je Buchung</div>
        <div
          :if={@sub.cadence != :monthly}
          class="whitespace-nowrap text-[11px] tabular-nums text-muted"
        >
          ≙ {Format.signed_amount(@sub.monthly_equivalent)} / Monat
        </div>
      </div>
    </div>
    """
  end

  defp summary_class do
    "flex cursor-pointer list-none items-center gap-2 px-3 py-3 text-[13px] font-medium text-strong " <>
      "marker:hidden [&::-webkit-details-marker]:hidden"
  end

  defp stability_dot(:very_stable), do: "bg-[var(--positive)]"
  defp stability_dot(:stable), do: "bg-warning"
  defp stability_dot(:variable), do: "bg-[var(--text-muted)]"
end
