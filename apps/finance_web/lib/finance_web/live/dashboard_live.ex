defmodule FinanceWeb.DashboardLive do
  use FinanceWeb, :live_view

  alias Finance.AccountGroups
  alias Finance.Banking
  alias Finance.Dashboard
  alias Finance.NetWorth
  alias Finance.Transactions
  alias FinanceWeb.MerchantIcon
  alias FinanceWeb.TransactionModal

  # Geometry of the forecast chart (SVG user units).
  @chart_width 600
  @chart_height 150

  # Geometry of the net worth chart (SVG user units).
  @net_worth_width 600
  @net_worth_height 160

  # Months shown per range button; nil shows everything.
  @net_worth_ranges [{"1y", "1 J", 12}, {"3y", "3 J", 36}, {"max", "Max", nil}]

  # "vor N Min." would go stale on an open page, so the clock ticks.
  @tick_ms 60_000

  @weekdays ~w(Montag Dienstag Mittwoch Donnerstag Freitag Samstag Sonntag)
  @months ~w(Januar Februar März April Mai Juni Juli August September Oktober November Dezember)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Transactions.subscribe(socket.assigns.current_scope)
      Banking.subscribe(socket.assigns.current_scope)
      :timer.send_interval(@tick_ms, :tick)
    end

    {:ok,
     socket
     |> assign(:now, DateTime.utc_now())
     |> assign(editing_transaction: nil, transaction_form: nil)
     |> assign(viewing_transaction: nil, viewing_account: nil)
     |> assign(:net_worth_range, "1y")
     |> load_net_worth()
     |> load_data()}
  end

  # The history converts foreign currencies with a live rate, so it loads
  # in the background instead of holding up the page.
  defp load_net_worth(socket) do
    scope = socket.assigns.current_scope
    assign_async(socket, :net_worth, fn -> {:ok, %{net_worth: NetWorth.history(scope)}} end)
  end

  # A click on a recent booking shows its details; editing is one step
  # further, so the small details sheet fits on a phone.
  @impl true
  def handle_event("show_transaction", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    transaction = Transactions.get_transaction!(scope, id)

    account =
      if transaction.account_id,
        do: Finance.Accounts.get_account!(scope, transaction.account_id)

    {:noreply,
     socket
     |> assign(viewing_transaction: transaction, viewing_account: account)
     |> assign(:groups, Finance.CategoryGroups.category_options(scope))}
  end

  # The category is the one field editable right in the details; the
  # broadcast from `set_group/3` refreshes the recent bookings.
  def handle_event("set_group", %{"transaction_id" => id, "group_id" => group_id}, socket)
      when group_id != "" do
    scope = socket.assigns.current_scope
    transaction = Transactions.get_transaction!(scope, id)
    {:ok, _} = Transactions.set_group(scope, transaction, group_id)

    {:noreply, assign(socket, :viewing_transaction, Transactions.get_transaction!(scope, id))}
  end

  def handle_event("set_group", _params, socket), do: {:noreply, socket}

  def handle_event("close_transaction_details", _params, socket) do
    {:noreply, assign(socket, viewing_transaction: nil, viewing_account: nil)}
  end

  # "Bearbeiten" in the details opens the shared edit dialog; accounts and
  # categories are only loaded for it.
  def handle_event("edit_transaction", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    transaction = Transactions.get_transaction!(scope, id)

    {:noreply,
     socket
     |> assign(viewing_transaction: nil, viewing_account: nil)
     |> assign(:editing_transaction, transaction)
     |> assign(:transaction_form, TransactionModal.build_form(transaction))
     |> assign(:accounts, Finance.Accounts.list_accounts(scope))
     |> assign(:groups, Finance.CategoryGroups.category_options(scope))}
  end

  def handle_event("net_worth_range", %{"range" => range}, socket) do
    range = if Enum.any?(@net_worth_ranges, &(elem(&1, 0) == range)), do: range, else: "1y"
    {:noreply, assign(socket, :net_worth_range, range)}
  end

  # Same collapse state as /accounts: it is stored on the group.
  def handle_event("toggle_account_group", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    group = AccountGroups.get!(scope, id)
    {:ok, _group} = AccountGroups.update(scope, group, %{expanded: not group.expanded})
    {:noreply, assign_account_rows(socket)}
  end

  def handle_event("close_transaction_form", _params, socket) do
    {:noreply, assign(socket, editing_transaction: nil, transaction_form: nil)}
  end

  def handle_event("save_transaction", %{"transaction" => attrs}, socket) do
    scope = socket.assigns.current_scope

    case TransactionModal.save(scope, socket.assigns.editing_transaction, attrs) do
      {:ok, _transaction} ->
        {:noreply,
         socket
         |> assign(editing_transaction: nil, transaction_form: nil)
         |> load_data()
         |> put_flash(:info, "Umsatz gespeichert.")}

      {:error, changeset} ->
        {:noreply, assign(socket, :transaction_form, to_form(changeset))}
    end
  end

  @impl true
  def handle_info({:transactions_imported, _count}, socket),
    do: {:noreply, socket |> load_net_worth() |> load_data()}

  def handle_info({:transactions_bulk_updated, _count}, socket), do: {:noreply, load_data(socket)}
  def handle_info({:transaction_updated, _transaction}, socket), do: {:noreply, load_data(socket)}

  def handle_info({:banking_synced, _connection_id}, socket),
    do: {:noreply, socket |> load_net_worth() |> load_data()}

  def handle_info(:tick, socket), do: {:noreply, assign(socket, :now, DateTime.utc_now())}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load_data(socket) do
    scope = socket.assigns.current_scope
    summary = Dashboard.summary(scope)

    socket
    |> assign(:summary, summary)
    |> assign(:now, DateTime.utc_now())
    |> assign(:chart, chart(summary.liquidity))
    |> assign(:hero, hero_amount(Enum.take(summary.wealth_balances, 1)))
    |> assign(:month_net, Decimal.sub(summary.month_income, summary.month_expenses))
    |> assign(:merchant_icons, Finance.Merchants.list(scope))
    |> assign_account_rows()
  end

  defp assign_account_rows(socket) do
    scope = socket.assigns.current_scope
    tree = AccountGroups.tree(scope, socket.assigns.summary.accounts)
    assign(socket, :account_rows, AccountGroups.rows(tree))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <div class="flex flex-wrap items-end justify-between gap-4 pb-2">
        <div>
          <p class="text-[13px] text-muted">{long_date(Date.utc_today())}</p>
          <h1 class="mt-0.5 text-3xl font-bold tracking-tight text-strong">Übersicht</h1>
        </div>
        <div class="flex items-center gap-4">
          <.link
            :if={@summary.last_synced_at}
            id="dashboard-last-sync"
            navigate={~p"/accounts"}
            title={"Zuletzt abgerufen am #{format_datetime(@summary.last_synced_at)}"}
            class="text-xs text-muted transition hover:text-strong"
          >
            Zuletzt abgerufen {time_ago(@summary.last_synced_at, @now)}
          </.link>
          <.link
            id="dashboard-import"
            navigate={~p"/transactions/import"}
            class={[
              "inline-flex items-center gap-1.5 rounded-full bg-[var(--accent)] px-4 py-1.5 text-[13px] font-medium",
              "text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] active:scale-[0.98]"
            ]}
          >
            <.icon name="hero-arrow-down-tray-mini" class="size-4" /> Importieren
          </.link>
        </div>
      </div>

      <section
        id="dashboard-wealth"
        class="surface-panel grid gap-8 p-6 sm:p-8 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]"
      >
        <div>
          <p class="text-xs font-medium text-muted">Gesamtvermögen</p>
          <p class="mt-2 text-5xl font-semibold leading-none tracking-tighter tabular-nums text-strong sm:text-6xl">
            {elem(@hero, 0)}<span class="text-2xl font-medium tracking-tight text-muted sm:text-3xl">{elem(
              @hero,
              1
            )}</span>
          </p>
          <%!-- Sums put EUR first; other currencies follow in small type --%>
          <p
            :if={length(@summary.wealth_balances) > 1}
            id="dashboard-wealth-other"
            class="mt-2 text-sm tabular-nums text-muted"
          >
            {Format.sums(Enum.drop(@summary.wealth_balances, 1))}
          </p>
          <dl class="mt-8 flex flex-wrap gap-x-8 gap-y-3 tabular-nums">
            <div>
              <dt class="text-xs font-medium text-muted">Konten</dt>
              <dd class="mt-0.5 text-[15px] font-semibold text-strong">
                {Format.sums(Enum.take(@summary.cash_balances, 1))}
              </dd>
              <dd
                :if={length(@summary.cash_balances) > 1}
                id="dashboard-cash-other"
                class="text-xs font-normal text-muted"
              >
                {Format.sums(Enum.drop(@summary.cash_balances, 1))}
              </dd>
            </div>
            <div>
              <dt class="text-xs font-medium text-muted">Depots</dt>
              <dd class="mt-0.5 text-[15px] font-semibold text-strong">
                {Format.sums(@summary.depot_balances)}
              </dd>
            </div>
          </dl>
        </div>

        <.link navigate={~p"/liquiditaet"} id="dashboard-liquidity-chart" class="group block min-w-0">
          <div class="flex items-baseline justify-between gap-3">
            <p class="text-xs font-medium text-muted">
              Kontostand · nächste {@summary.liquidity_days} Tage
            </p>
            <span class="text-xs text-[var(--accent)] opacity-0 transition group-hover:opacity-100">
              Liquidität <.icon name="hero-chevron-right-mini" class="size-3.5" />
            </span>
          </div>
          <svg
            viewBox={"0 0 #{@chart.width} #{@chart.height}"}
            class="mt-3 h-auto w-full overflow-visible"
            role="img"
            aria-label="Prognose des Kontostands"
          >
            <defs>
              <linearGradient id="dashboard-liquidity-fill" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0" stop-color="var(--accent)" stop-opacity="0.18" />
                <stop offset="1" stop-color="var(--accent)" stop-opacity="0" />
              </linearGradient>
            </defs>
            <path d={@chart.area} fill="url(#dashboard-liquidity-fill)" />
            <path
              d={@chart.line}
              fill="none"
              stroke="var(--accent)"
              stroke-width="2"
              stroke-linejoin="round"
              stroke-linecap="round"
            />
            <circle
              cx={elem(@chart.low, 0)}
              cy={elem(@chart.low, 1)}
              r="4.5"
              fill="var(--bg-elevated)"
              stroke={if(@summary.liquidity_tight?, do: "var(--negative)", else: "var(--accent)")}
              stroke-width="2"
            />
          </svg>
          <div class="mt-2 flex justify-between text-[11px] text-muted">
            <span>Heute</span>
            <span>{short_date(@summary.liquidity.end_date)}</span>
          </div>
        </.link>
      </section>

      <section id="dashboard-net-worth" class="surface-panel p-6 sm:p-8">
        <div class="flex flex-wrap items-baseline justify-between gap-3">
          <p class="text-xs font-medium text-muted">Vermögensverlauf</p>
          <div class="flex gap-1" role="group" aria-label="Zeitraum">
            <button
              :for={{key, label, _months} <- net_worth_ranges()}
              id={"net-worth-range-#{key}"}
              type="button"
              phx-click="net_worth_range"
              phx-value-range={key}
              aria-pressed={to_string(@net_worth_range == key)}
              class={[
                "rounded-full px-2.5 py-0.5 text-xs transition",
                if(@net_worth_range == key,
                  do: "bg-[var(--accent-soft)] font-medium text-strong",
                  else: "text-muted hover:text-strong"
                )
              ]}
            >
              {label}
            </button>
          </div>
        </div>
        <.async_result :let={history} assign={@net_worth}>
          <:loading>
            <p class="mt-4 text-[13px] text-muted">Verlauf wird geladen …</p>
          </:loading>
          <:failed>
            <p class="mt-4 text-[13px] text-muted">Der Verlauf konnte nicht geladen werden.</p>
          </:failed>
          <%= case net_worth_points(history, @net_worth_range) do %>
            <% points when length(points) < 2 -> %>
              <p id="net-worth-empty" class="mt-4 text-[13px] text-muted">
                Für einen Verlauf braucht es Buchungen aus mindestens zwei Monaten.
              </p>
            <% points -> %>
              <% chart = net_worth_chart(points) %>
              <p class="mt-2 text-sm tabular-nums text-muted">
                <span class="text-[15px] font-semibold text-strong">
                  {Format.amount(List.last(points).total)}
                </span>
                <span id="net-worth-change">
                  {Format.signed_amount(
                    Decimal.sub(List.last(points).total, List.first(points).total)
                  )} seit {month_year(List.first(points).date)}
                </span>
              </p>
              <svg
                id="net-worth-chart"
                viewBox={"0 0 #{chart.width} #{chart.height}"}
                class="mt-3 h-auto w-full overflow-visible"
                role="img"
                aria-label="Verlauf des Gesamtvermögens"
              >
                <path d={chart.total_area} fill="var(--text-muted)" fill-opacity="0.18" />
                <path d={chart.accounts_area} fill="var(--accent)" fill-opacity="0.18" />
                <path
                  d={chart.total_line}
                  fill="none"
                  stroke="var(--accent)"
                  stroke-width="2"
                  stroke-linejoin="round"
                  stroke-linecap="round"
                />
              </svg>
              <div class="mt-2 flex justify-between text-[11px] text-muted">
                <span>{month_year(List.first(points).date)}</span>
                <span>Heute</span>
              </div>
              <div class="mt-3 flex flex-wrap gap-x-5 gap-y-1 text-[11px] text-muted">
                <span class="inline-flex items-center gap-1.5">
                  <span class="size-2 rounded-sm bg-[var(--accent)] opacity-60"></span> Konten
                </span>
                <span class="inline-flex items-center gap-1.5">
                  <span class="size-2 rounded-sm bg-[var(--text-muted)] opacity-60"></span> Depots
                </span>
                <span
                  :if={
                    history.depots_since &&
                      Date.compare(history.depots_since, List.first(points).date) == :gt
                  }
                  id="net-worth-depots-since"
                >
                  Depotwerte erst ab {format_date(history.depots_since)}
                </span>
                <span :if={history.converted_currencies != []} id="net-worth-converted">
                  {Enum.join(history.converted_currencies, ", ")} zum heutigen Kurs umgerechnet
                </span>
                <span :if={history.missing_currencies != []} id="net-worth-missing">
                  ohne {Enum.join(history.missing_currencies, ", ")} (kein Kurs)
                </span>
              </div>
          <% end %>
        </.async_result>
      </section>

      <div class="grid grid-cols-1 gap-4 md:grid-cols-2 2xl:grid-cols-4">
        <section id="dashboard-month" class="surface-panel p-6">
          <p class="text-xs font-medium text-muted">{month_name(Date.utc_today())} bisher</p>
          <p class={[
            "mt-2 text-2xl font-semibold tracking-tight tabular-nums",
            if(Decimal.negative?(@month_net), do: "text-strong", else: "text-[var(--positive)]")
          ]}>
            {Format.signed_amount(@month_net)}
          </p>
          <div class="mt-4 flex h-1.5 overflow-hidden rounded-full bg-[var(--bg-soft)]">
            <span
              class="bg-[var(--positive)] transition-[width] duration-500"
              style={"width: #{income_share(@summary)}%"}
            />
            <span class="flex-1 bg-[var(--text-muted)] opacity-40" />
          </div>
          <div class="mt-2.5 flex flex-wrap justify-between gap-2 text-xs tabular-nums text-muted">
            <span>Einnahmen {Format.amount(@summary.month_income)}</span>
            <span>Ausgaben {Format.amount(@summary.month_expenses)}</span>
          </div>
        </section>

        <.link
          :if={@summary.month_end}
          navigate={~p"/liquiditaet"}
          id="dashboard-month-end"
          class="surface-panel block p-6 transition hover:-translate-y-px"
        >
          <p class="text-xs font-medium text-muted">Ende des Monats</p>
          <p class={[
            "mt-2 text-2xl font-semibold tracking-tight tabular-nums",
            if(month_end_tight?(@summary),
              do: "text-[var(--negative)]",
              else: "text-strong"
            )
          ]}>
            {Format.amount(@summary.month_end.balance)}
          </p>
          <p class="mt-4 text-xs text-muted">
            voraussichtlich am {long_short_date(@summary.month_end.date)}
          </p>
        </.link>

        <.link
          navigate={~p"/liquiditaet"}
          id="dashboard-liquidity"
          class="surface-panel block p-6 transition hover:-translate-y-px"
        >
          <p class="text-xs font-medium text-muted">
            Tiefster Stand · nächste {@summary.liquidity_days} Tage
          </p>
          <p class={[
            "mt-2 text-2xl font-semibold tracking-tight tabular-nums",
            if(@summary.liquidity_tight?, do: "text-[var(--negative)]", else: "text-strong")
          ]}>
            {Format.amount(@summary.liquidity.low_point.balance)}
          </p>
          <p class="mt-4 text-xs text-muted">
            am {long_short_date(@summary.liquidity.low_point.date)} · Reserve {Format.amount(
              @summary.liquidity_threshold
            )}
          </p>
        </.link>

        <section id="dashboard-upcoming" class="surface-panel p-6">
          <p class="text-xs font-medium text-muted">Demnächst</p>
          <p :if={@summary.liquidity.events == []} class="mt-3 text-[13px] text-muted">
            Keine erwarteten Buchungen.
          </p>
          <ul class="mt-1.5 divide-y divide-[var(--border-faint)]">
            <li
              :for={event <- Enum.take(@summary.liquidity.events, 3)}
              class="flex items-center justify-between gap-3 py-2 text-[13px]"
            >
              <span class="flex min-w-0 items-center gap-2">
                <span class="truncate font-medium text-strong">{event.label}</span>
                <span class={[
                  "shrink-0 rounded-md px-1.5 py-0.5 text-[11px]",
                  if(event.overdue,
                    do: "bg-[var(--negative-soft)] text-[var(--negative)]",
                    else: "bg-[var(--bg-soft)] text-muted"
                  )
                ]}>
                  {relative_day(event.date)}
                </span>
              </span>
              <span class={[
                "shrink-0 font-medium tabular-nums",
                amount_class(event.amount)
              ]}>
                {Format.signed_amount(event.amount)}
              </span>
            </li>
          </ul>
        </section>
      </div>

      <div class="grid grid-cols-1 gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.25fr)]">
        <section id="dashboard-accounts" class="surface-panel self-start px-6 py-5">
          <div class="flex items-baseline justify-between">
            <h2 class="text-[15px] font-semibold tracking-tight text-strong">Konten & Depots</h2>
            <.link navigate={~p"/accounts"} class="text-[13px] text-[var(--accent)] hover:underline">
              Verwalten
            </.link>
          </div>

          <p :if={@summary.accounts == []} class="mt-3 text-[13px] text-muted">
            Noch keine Konten angelegt.
            <.link navigate={~p"/accounts"} class="font-medium text-[var(--accent)] hover:underline">
              Jetzt anlegen
            </.link>
          </p>

          <ul class="mt-2 divide-y divide-[var(--border-faint)]">
            <%= for row <- @account_rows do %>
              <li
                :if={row.kind == :group}
                id={"dashboard-account-group-#{row.group.id}"}
                style={"padding-left: #{row.depth * 1.25}rem"}
              >
                <button
                  type="button"
                  id={"dashboard-toggle-group-#{row.group.id}"}
                  phx-click="toggle_account_group"
                  phx-value-id={row.group.id}
                  aria-expanded={to_string(not row.collapsed)}
                  title={if row.collapsed, do: "Gruppe aufklappen", else: "Gruppe zuklappen"}
                  class="flex w-full cursor-pointer items-center gap-2 py-2.5 text-left"
                >
                  <.icon
                    name="hero-chevron-right-mini"
                    class={
                      if(row.collapsed,
                        do: "size-4 shrink-0 text-muted transition-transform duration-200",
                        else: "size-4 shrink-0 rotate-90 text-muted transition-transform duration-200"
                      )
                    }
                  />
                  <.icon name={group_icon(row.group.icon)} class="size-4 shrink-0 text-muted" />
                  <span class="min-w-0 flex-1 truncate text-[13px] font-semibold text-strong">
                    {row.group.name}
                  </span>
                  <span class="shrink-0 text-[13px] font-semibold tabular-nums text-strong">
                    {Format.sums(row.totals)}
                  </span>
                </button>
              </li>
              <li
                :if={row.kind == :account}
                id={"dashboard-account-#{row.account.id}"}
                style={"padding-left: #{row.depth * 1.25}rem"}
              >
                <.link
                  navigate={~p"/transactions?account_id=#{row.account.id}"}
                  class="flex items-center gap-3 py-2.5"
                >
                  <MerchantIcon.bank_tile
                    name={row.account.bank || row.account.name}
                    fallback={row.account.name}
                    icons={@merchant_icons}
                  />
                  <div class="min-w-0 flex-1">
                    <div class="truncate text-[13.5px] font-medium text-strong">
                      {row.account.name}
                    </div>
                    <div class="truncate text-xs text-muted">
                      {row.account.bank || "—"} · {row.account.transaction_count}
                      {ngettext("Buchung", "Buchungen", row.account.transaction_count)}
                    </div>
                  </div>
                  <div class={[
                    "shrink-0 text-[13.5px] font-medium tabular-nums",
                    if(Decimal.negative?(row.account.current_balance),
                      do: "text-[var(--negative)]",
                      else: "text-strong"
                    )
                  ]}>
                    {Format.sums(row.account.balances)}
                  </div>
                </.link>
              </li>
            <% end %>

            <li
              :for={depot <- @summary.depots}
              id={"dashboard-depot-#{depot.id}"}
              class="flex items-center gap-3 py-2.5"
            >
              <MerchantIcon.bank_tile name={depot.bank || depot.name} icons={@merchant_icons} />
              <div class="min-w-0 flex-1">
                <div class="truncate text-[13.5px] font-medium text-strong">{depot.name}</div>
                <div class="truncate text-xs text-muted">
                  Depot · {length(depot.holdings)}
                  {ngettext("Position", "Positionen", length(depot.holdings))}
                </div>
              </div>
              <div class="shrink-0 text-[13.5px] font-medium tabular-nums text-strong">
                {Format.amount(depot.total)}
              </div>
            </li>
          </ul>

          <.link
            :if={@summary.depots != []}
            navigate={~p"/depots/steuern"}
            id="dashboard-allowance"
            class="mt-2 block rounded-lg bg-[var(--bg-soft)] px-3 py-2.5 transition hover:-translate-y-px"
          >
            <div class="flex items-baseline justify-between gap-3 text-xs">
              <span class="font-medium text-strong">
                Sparer-Pauschbetrag {@summary.allowance.year}
              </span>
              <span class="tabular-nums text-muted">
                {Format.amount(@summary.allowance.used)} von {Format.amount(
                  @summary.allowance.allowance
                )}
              </span>
            </div>
            <div class="mt-2 h-1.5 overflow-hidden rounded-full bg-[var(--border-faint)]">
              <span
                class="block h-full rounded-full bg-[var(--accent)] transition-[width] duration-500"
                style={"width: #{allowance_share(@summary.allowance)}%"}
              />
            </div>
            <p class="mt-1.5 text-[11px] text-muted">
              Verkäufe, Dividenden und Zinsen aus deinen Depots und Konten.
            </p>
          </.link>

          <p :if={@summary.depots == []} class="mt-3 text-[13px] text-muted">
            Noch keine Depots angelegt.
            <.link navigate={~p"/depots"} class="font-medium text-[var(--accent)] hover:underline">
              Jetzt anlegen
            </.link>
          </p>
        </section>

        <section id="dashboard-recent" class="surface-panel self-start px-6 py-5">
          <div class="flex items-baseline justify-between">
            <h2 class="text-[15px] font-semibold tracking-tight text-strong">Letzte Buchungen</h2>
            <.link
              navigate={~p"/transactions"}
              class="text-[13px] text-[var(--accent)] hover:underline"
            >
              Alle anzeigen
            </.link>
          </div>

          <p :if={@summary.recent == []} class="mt-3 text-[13px] text-muted">
            Noch keine Buchungen. Über den Import oder eine Bankverbindung kommen die ersten.
          </p>

          <ul class="mt-2 divide-y divide-[var(--border-faint)]">
            <li :for={transaction <- @summary.recent} id={"dashboard-transaction-#{transaction.id}"}>
              <button
                type="button"
                id={"show-dashboard-transaction-#{transaction.id}"}
                phx-click="show_transaction"
                phx-value-id={transaction.id}
                title="Details anzeigen"
                class="-mx-2 flex w-[calc(100%+1rem)] cursor-pointer items-center gap-3 rounded-lg px-2 py-2.5 text-left transition-colors hover:bg-[var(--bg-base)] focus-visible:bg-[var(--bg-base)] focus-visible:outline-none"
              >
                <MerchantIcon.avatar transaction={transaction} icons={@merchant_icons} />
                <div class="min-w-0 flex-1">
                  <div class="truncate text-[13.5px] font-medium text-strong">
                    {counterparty(transaction)}
                  </div>
                  <div class="truncate text-xs text-muted">
                    <span :if={transaction.group}>{transaction.group.name} · </span>{relative_day(
                      transaction.booking_date
                    )}
                  </div>
                </div>
                <div class={[
                  "shrink-0 whitespace-nowrap text-[13.5px] font-medium tabular-nums",
                  amount_class(transaction.amount)
                ]}>
                  {Format.signed_amount(transaction.amount, transaction.currency)}
                </div>
              </button>
            </li>
          </ul>
        </section>
      </div>

      <section
        :if={
          @summary.budgets != [] or @summary.anomalies != [] or
            @summary.booking_anomalies != [] or @summary.liquidity_tight? or
            @summary.expiring_consents != [] or @summary.unassigned_count > 0 or
            Enum.any?(@summary.allowance.depots, & &1.over?)
        }
        id="dashboard-alerts"
        class="surface-panel px-6 py-2"
      >
        <h2 class="sr-only">Hinweise</h2>
        <ul class="divide-y divide-[var(--border-faint)] text-[13px] text-strong">
          <.hint :if={@summary.liquidity_tight?} icon="hero-arrow-trending-down" tone="warning">
            Liquidität fällt am {format_date(@summary.liquidity.low_point.date)} auf
            <strong>{Format.amount(@summary.liquidity.low_point.balance)}</strong>
            <span class="text-muted">(Reserve {Format.amount(@summary.liquidity_threshold)})</span>
            <:action navigate={~p"/liquiditaet"}>Liquidität</:action>
          </.hint>

          <.hint :for={budget <- @summary.budgets} icon="hero-chart-pie" tone="warning">
            Budget <strong>{budget.group.name}</strong>
            überschritten
            <span class="text-muted">
              ({Format.amount(budget.current_spend, budget.group.currency)} von {Format.amount(
                budget.budget_amount,
                budget.group.currency
              )})
            </span>
            <:action navigate={~p"/categories"}>Kategorien</:action>
          </.hint>

          <.hint
            :for={row <- Enum.filter(@summary.allowance.depots, & &1.over?)}
            icon="hero-receipt-percent"
            tone="warning"
          >
            Gewinne bei <strong>{row.depot.name}</strong>
            über dem Freistellungsauftrag
            <span class="text-muted">
              ({Format.amount(row.income)} von {Format.amount(row.exemption_order || Decimal.new(0))})
            </span>
            <:action navigate={~p"/depots/steuern"}>Steuern</:action>
          </.hint>

          <.hint :for={anomaly <- @summary.anomalies} icon="hero-sparkles">
            Ungewöhnlich hohe Ausgaben in <strong>{anomaly.group.name}</strong>
            <span class="text-muted">
              ({Format.amount(anomaly.comparison_spend)} statt Ø {Format.amount(anomaly.baseline_avg)})
            </span>
            <:action navigate={~p"/reports"}>Auswertungen</:action>
          </.hint>

          <.hint :for={anomaly <- @summary.booking_anomalies} icon="hero-sparkles">
            <strong>{anomaly.counterparty}</strong>
            ungewöhnlich teuer
            <span class="text-muted">
              ({Format.amount(anomaly.amount, Map.get(anomaly.transaction, :currency))} statt Ø {Format.amount(
                anomaly.median_amount,
                Map.get(anomaly.transaction, :currency)
              )})
            </span>
            <:action navigate={~p"/reports"}>Auswertungen</:action>
          </.hint>

          <.hint :for={connection <- @summary.expiring_consents} icon="hero-key" tone="warning">
            Einwilligung für <strong>{connection.aspsp_name}</strong>
            läuft am {format_datetime(connection.consent_valid_until)} ab
            <:action navigate={~p"/accounts"}>Erneut verbinden</:action>
          </.hint>

          <.hint :if={@summary.unassigned_count > 0} icon="hero-inbox-arrow-down">
            {@summary.unassigned_count}
            {ngettext("Buchung ist", "Buchungen sind", @summary.unassigned_count)} noch keinem Konto zugeordnet.
            <:action navigate={~p"/transactions?account_id=unassigned"}>Zuordnen</:action>
          </.hint>
        </ul>
      </section>

      <.transaction_details
        :if={@viewing_transaction}
        transaction={@viewing_transaction}
        account={@viewing_account}
        groups={@groups}
        icons={@merchant_icons}
      />

      <TransactionModal.transaction_modal
        :if={@transaction_form}
        form={@transaction_form}
        accounts={@accounts}
        groups={@groups}
        new?={false}
      />
    </Layouts.app>
    """
  end

  # Read-only sheet for one booking: a bottom sheet on phones, a centered
  # dialog from `sm` up.
  attr :transaction, :map, required: true
  attr :account, :map, default: nil
  attr :groups, :list, required: true
  attr :icons, :map, required: true

  defp transaction_details(assigns) do
    ~H"""
    <div
      id="transaction-details"
      class="fixed inset-0 z-50 flex items-end justify-center bg-black/40 sm:items-center sm:p-4"
      phx-window-keydown="close_transaction_details"
      phx-key="escape"
    >
      <div
        class="flex max-h-[90dvh] w-full max-w-md flex-col rounded-t-2xl border border-base-300 bg-base-100 pb-[env(safe-area-inset-bottom)] shadow-xl sm:rounded-lg sm:pb-0"
        phx-click-away="close_transaction_details"
      >
        <div class="flex items-center gap-3 border-b border-base-300 px-5 py-4">
          <MerchantIcon.avatar transaction={@transaction} icons={@icons} />
          <div class="min-w-0 flex-1">
            <h2 class="truncate text-[15px] font-semibold text-strong">
              {counterparty(@transaction)}
            </h2>
            <p class="text-xs text-muted">{format_date(@transaction.booking_date)}</p>
          </div>
          <button
            type="button"
            phx-click="close_transaction_details"
            aria-label="Schließen"
            class="text-base-content/40 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>

        <div class="min-h-0 flex-1 overflow-y-auto px-5 py-4">
          <p class={[
            "text-2xl font-semibold tracking-tight tabular-nums",
            amount_class(@transaction.amount)
          ]}>
            {Format.signed_amount(@transaction.amount, @transaction.currency)}
          </p>

          <dl class="mt-4 divide-y divide-[var(--border-faint)] text-[13px]">
            <.detail_row label="Konto">{(@account && @account.name) || "—"}</.detail_row>
            <%!-- Split bookings carry their categories on the parts. --%>
            <div :if={@transaction.splitted != 1} class="flex items-center gap-4 py-2.5">
              <label for="transaction-details-group" class="w-32 shrink-0 text-muted">
                Kategorie
              </label>
              <form id="transaction-details-group-form" phx-change="set_group" class="min-w-0 flex-1">
                <input type="hidden" name="transaction_id" value={@transaction.id} />
                <select
                  name="group_id"
                  id="transaction-details-group"
                  class={[
                    "w-full cursor-pointer truncate rounded-md border border-base-300 bg-base-100 px-2 py-1 text-base sm:text-[13px]",
                    if(@transaction.group_id, do: "text-strong", else: "text-[var(--accent)]")
                  ]}
                >
                  <option value="">Kategorie wählen</option>
                  <option
                    :for={{label, id} <- @groups}
                    value={id}
                    selected={@transaction.group_id == id}
                  >
                    {label}
                  </option>
                </select>
              </form>
            </div>
            <.detail_row :if={@transaction.splitted == 1} label="Kategorie">
              Aufgeteilt in {length(@transaction.parts)} {ngettext(
                "Teil",
                "Teile",
                length(@transaction.parts)
              )}
            </.detail_row>
            <.detail_row
              :if={@transaction.value_date && @transaction.value_date != @transaction.booking_date}
              label="Wertstellung"
            >
              {format_date(@transaction.value_date)}
            </.detail_row>
            <.detail_row :if={@transaction.purpose} label="Verwendungszweck">
              {@transaction.purpose}
            </.detail_row>
            <.detail_row :if={@transaction.tags != []} label="Tags">
              {Enum.join(@transaction.tags, ", ")}
            </.detail_row>
            <.detail_row :if={@transaction.notes} label="Notiz">{@transaction.notes}</.detail_row>
          </dl>
        </div>

        <div class="flex justify-end gap-2 border-t border-base-300 px-5 py-3">
          <button
            type="button"
            phx-click="close_transaction_details"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Schließen
          </button>
          <button
            type="button"
            id="edit-dashboard-transaction"
            phx-click="edit_transaction"
            phx-value-id={@transaction.id}
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Bearbeiten
          </button>
        </div>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp detail_row(assigns) do
    ~H"""
    <div class="flex gap-4 py-2.5">
      <dt class="w-32 shrink-0 text-muted">{@label}</dt>
      <dd class="min-w-0 flex-1 break-words text-strong">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  # One calm row of the hints panel: a tinted icon, the message and a link.
  attr :icon, :string, required: true
  attr :tone, :string, default: "info", values: ~w(info warning)
  slot :inner_block, required: true

  slot :action, required: true do
    attr :navigate, :string, required: true
  end

  defp hint(assigns) do
    ~H"""
    <li class="flex items-center gap-3 py-3">
      <span class={[
        "grid size-7 shrink-0 place-items-center rounded-lg",
        if(@tone == "warning",
          do: "bg-warning/15 text-warning",
          else: "bg-[var(--accent-soft)] text-[var(--accent)]"
        )
      ]}>
        <.icon name={@icon} class="size-4" />
      </span>
      <span class="min-w-0 flex-1">{render_slot(@inner_block)}</span>
      <.link
        :for={action <- @action}
        navigate={action.navigate}
        class="shrink-0 text-[13px] font-medium text-[var(--accent)] hover:underline"
      >
        {render_slot(action)}
      </.link>
    </li>
    """
  end

  defp counterparty(%{payee: payee, payer: payer}), do: payee || payer || "—"

  defp amount_class(%Decimal{} = amount) do
    if Decimal.negative?(amount), do: "text-strong", else: "text-[var(--positive)]"
  end

  # Splits "184.620,35 €" into "184.620" and ",35 €" so the cents can be set
  # smaller. A non-euro amount is shown as it comes.
  defp hero_amount(balances) do
    text = Format.sums(balances)

    case Regex.run(~r/^(.*?)(,\d{2}\s*€)$/u, text) do
      [_, main, rest] -> {main, rest}
      _ -> {text, ""}
    end
  end

  # Share of income in the month's money flow, as a percentage for the bar.
  defp income_share(%{month_income: income, month_expenses: expenses}) do
    total = Decimal.add(income, expenses)

    if Decimal.gt?(total, 0),
      do: income |> Decimal.div(total) |> Decimal.mult(100) |> Decimal.round(1),
      else: 0
  end

  # Line and area paths of the daily forecast plus the position of its low
  # point, in SVG user units.
  defp chart(%{daily: daily, low_point: low_point}) do
    values = Enum.map(daily, &Decimal.to_float(&1.balance))
    {min, max} = Enum.min_max(values, fn -> {0.0, 0.0} end)
    span = max(max - min, 1.0)
    steps = max(length(values) - 1, 1)
    pad = 8

    points =
      values
      |> Enum.with_index()
      |> Enum.map(fn {value, index} ->
        {round1(index * @chart_width / steps),
         round1(pad + (@chart_height - 2 * pad) * (1 - (value - min) / span))}
      end)

    line =
      points
      |> Enum.with_index()
      |> Enum.map_join(" ", fn
        {{x, y}, 0} -> "M#{x},#{y}"
        {{x, y}, _} -> "L#{x},#{y}"
      end)

    {last_x, _} = List.last(points, {0, 0})
    low_index = Enum.find_index(daily, &(&1.date == low_point.date)) || 0

    %{
      width: @chart_width,
      height: @chart_height,
      line: line,
      area: "#{line} L#{last_x},#{@chart_height} L0,#{@chart_height} Z",
      low: Enum.at(points, low_index, {0, @chart_height})
    }
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  # Below the reserve at month end: same colour as a tight trough.
  defp month_end_tight?(%{month_end: %{balance: balance}, liquidity_threshold: threshold}),
    do: Decimal.lt?(balance, threshold)

  defp net_worth_ranges, do: @net_worth_ranges

  # Points of the selected range: the last N month ends plus today.
  defp net_worth_points(%{points: points}, range) do
    case List.keyfind(@net_worth_ranges, range, 0) do
      {_key, _label, nil} -> points
      {_key, _label, months} -> Enum.take(points, -(months + 1))
      nil -> points
    end
  end

  # Depots stack on top of the accounts; the line is the total. The scale
  # includes zero so the stacked areas keep their proportions.
  defp net_worth_chart(points) do
    accounts = Enum.map(points, &Decimal.to_float(&1.accounts))
    totals = Enum.map(points, &Decimal.to_float(&1.total))
    min = Enum.min([0.0 | accounts ++ totals])
    max = Enum.max([0.0 | accounts ++ totals])
    span = max(max - min, 1.0)
    steps = max(length(points) - 1, 1)
    pad = 8

    xy = fn values ->
      values
      |> Enum.with_index()
      |> Enum.map(fn {value, index} ->
        {round1(index * @net_worth_width / steps),
         round1(pad + (@net_worth_height - 2 * pad) * (1 - (value - min) / span))}
      end)
    end

    zero_y = round1(pad + (@net_worth_height - 2 * pad) * (1 - (0.0 - min) / span))
    total_line = svg_path(xy.(totals))
    accounts_line = svg_path(xy.(accounts))

    %{
      width: @net_worth_width,
      height: @net_worth_height,
      total_line: total_line,
      total_area: "#{total_line} L#{@net_worth_width},#{zero_y} L0,#{zero_y} Z",
      accounts_area: "#{accounts_line} L#{@net_worth_width},#{zero_y} L0,#{zero_y} Z"
    }
  end

  defp svg_path(points) do
    points
    |> Enum.with_index()
    |> Enum.map_join(" ", fn
      {{x, y}, 0} -> "M#{x},#{y}"
      {{x, y}, _} -> "L#{x},#{y}"
    end)
  end

  defp month_year(%Date{} = date), do: Calendar.strftime(date, "%m/%Y")

  defp time_ago(%DateTime{} = then, %DateTime{} = now) do
    minutes = div(max(DateTime.diff(now, then), 0), 60)

    cond do
      minutes < 1 -> "gerade eben"
      minutes < 60 -> "vor #{minutes} Min."
      minutes < 24 * 60 -> "vor #{div(minutes, 60)} Std."
      true -> "am #{format_datetime(then)}"
    end
  end

  defp relative_day(%Date{} = date) do
    case Date.diff(date, Date.utc_today()) do
      0 -> "heute"
      1 -> "morgen"
      -1 -> "gestern"
      days when days > 1 and days < 7 -> "in #{days} Tagen"
      _ -> short_date(date)
    end
  end

  defp relative_day(_), do: "—"

  defp long_date(%Date{} = date) do
    weekday = Enum.at(@weekdays, Date.day_of_week(date) - 1)
    "#{weekday}, #{date.day}. #{month_name(date)}"
  end

  defp long_short_date(%Date{} = date), do: "#{date.day}. #{month_name(date)}"

  defp short_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.")

  defp month_name(%Date{month: month}), do: Enum.at(@months, month - 1)

  # Group icons are hero icon names; anything else falls back to a folder.
  defp group_icon("hero-" <> _ = name), do: name
  defp group_icon(_), do: "hero-folder-mini"

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")
  defp format_date(_), do: "—"

  defp format_datetime(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%d.%m.%Y %H:%M")
  defp format_datetime(_), do: "—"

  defp allowance_share(%{used: used, allowance: allowance}) do
    used |> Decimal.div(allowance) |> Decimal.mult(100) |> Decimal.min(100) |> Decimal.round(1)
  end
end
