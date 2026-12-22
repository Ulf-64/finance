defmodule FinanceWeb.ReportLive do
  use FinanceWeb, :live_view

  alias Finance.AccountGroups
  alias Finance.Accounts
  alias Finance.CategoryGroups
  alias Finance.Transactions
  alias Finance.TransactionGroup

  @cashflow_months 12

  # Ring segments before the rest is folded into "Weitere".
  @ring_segments 6
  @ring_radius 88
  @ring_palette ~w(#0a84ff #30d158 #ff9f0a #ff375f #bf5af2 #64d2ff)

  @months ~w(Januar Februar März April Mai Juni Juli August September Oktober November Dezember)

  @impl true
  def mount(_params, _session, socket) do
    {from, to} = period_range(:month, Date.utc_today())

    {:ok,
     socket
     |> assign(:period, :month)
     |> assign(:from_date, from)
     |> assign(:to_date, to)
     |> assign(:account_filter, "")
     |> assign(:account_options, account_options(socket.assigns.current_scope))
     |> assign(:currency, Accounts.default_currency(socket.assigns.current_scope))
     |> assign(:currency_options, Transactions.list_currencies(socket.assigns.current_scope))
     |> load_data()}
  end

  @impl true
  def handle_event("filter", %{"from" => from_param, "to" => to_param} = params, socket) do
    from = parse_date(from_param) || socket.assigns.from_date
    to = parse_date(to_param) || socket.assigns.to_date

    # The form posts the dates with every change; only a changed date turns
    # the calendar period into a custom range.
    period =
      if from == socket.assigns.from_date and to == socket.assigns.to_date,
        do: socket.assigns.period,
        else: :custom

    {:noreply,
     socket
     |> assign(period: period, from_date: from, to_date: to)
     |> assign(:account_filter, Map.get(params, "accounts", socket.assigns.account_filter))
     |> assign(:currency, Map.get(params, "currency", socket.assigns.currency))
     |> load_data()}
  end

  def handle_event("set_period", %{"period" => period}, socket)
      when period in ~w(month quarter year) do
    period = String.to_existing_atom(period)
    # Anchored at the end, so year → quarter lands on the running quarter
    # (or the last one of a past year).
    {from, to} = period_range(period, socket.assigns.to_date)

    {:noreply, socket |> assign(period: period, from_date: from, to_date: to) |> load_data()}
  end

  def handle_event("step", %{"dir" => dir}, %{assigns: %{period: period}} = socket)
      when dir in ["-1", "1"] and period != :custom do
    anchor =
      Date.shift(socket.assigns.from_date, month: period_months(period) * String.to_integer(dir))

    socket =
      if Date.compare(anchor, Date.utc_today()) == :gt do
        socket
      else
        {from, to} = period_range(period, anchor)
        socket |> assign(from_date: from, to_date: to) |> load_data()
      end

    {:noreply, socket}
  end

  def handle_event("step", _params, socket), do: {:noreply, socket}

  defp load_data(socket) do
    scope = socket.assigns.current_scope
    from = socket.assigns.from_date
    to = socket.assigns.to_date
    currency = socket.assigns.currency

    # Everything period-based follows the account selection and the currency
    # (SPECIFICATION.md §6.11.1): amounts are never converted.
    opts = [
      account_ids: selected_account_ids(scope, socket.assigns.account_filter),
      currency: currency
    ]

    rows = Transactions.expenses_by_group(scope, from, to, opts)
    expenses = Enum.reduce(rows, Decimal.new(0), fn r, acc -> Decimal.add(acc, r.total) end)
    income = Transactions.income_total(scope, from, to, opts)
    income_rows = Transactions.income_by_group(scope, from, to, opts)
    net = Decimal.sub(income, expenses)

    {prev_from, prev_to} = previous_period(socket.assigns.period, from, to)
    prev_rows = Transactions.expenses_by_group(scope, prev_from, prev_to, opts)
    prev_income_rows = Transactions.income_by_group(scope, prev_from, prev_to, opts)
    prev_expenses = Enum.reduce(prev_rows, Decimal.new(0), &Decimal.add(&1.total, &2))
    prev_income = Transactions.income_total(scope, prev_from, prev_to, opts)
    prev_net = Decimal.sub(prev_income, prev_expenses)

    counterparties = Transactions.top_counterparties(scope, from, to, [limit: 10] ++ opts)
    cashflow = Transactions.cashflow_by_month(scope, to, @cashflow_months, opts)

    # `show_in_reports` hides a budget from the list (and the dashboard).
    budgets =
      scope
      |> Transactions.budgets_with_current_spend()
      |> Enum.filter(&(&1.group.currency == currency and &1.group.show_in_reports))

    tree = CategoryGroups.tree(scope)
    expense_breakdown = breakdown(tree, rows, prev_rows)
    income_breakdown = breakdown(tree, income_rows, prev_income_rows)

    socket
    |> assign(:rows, rows)
    |> assign(:expenses, expenses)
    |> assign(:income, income)
    |> assign(:net, net)
    |> assign(:savings_rate, savings_rate(net, income))
    |> assign(:prev_expenses, prev_expenses)
    |> assign(:prev_income, prev_income)
    |> assign(:prev_net, prev_net)
    |> assign(:prev_from, prev_from)
    |> assign(:prev_to, prev_to)
    |> assign(:prev_totals, expense_breakdown.prev_totals)
    |> assign(:counterparties, counterparties)
    |> assign(:cashflow, cashflow_bars(cashflow, from, to))
    |> assign(:cashflow_empty?, cashflow == [])
    |> assign(:budgets, budgets)
    |> assign(:budget_rows, CategoryGroups.budget_rows(tree, budgets))
    |> assign(:category_rows, expense_breakdown.category_rows)
    |> assign(:ring, expense_breakdown.ring)
    |> assign(:income_rows, income_rows)
    |> assign(:income_breakdown, income_breakdown)
    |> assign(:anomalies, Transactions.detect_anomalies(scope, currency: currency))
    |> assign(
      :booking_anomalies,
      Transactions.detect_booking_anomalies(scope, currency: currency)
    )
    |> assign(
      :forecast,
      Transactions.expense_forecast_for_current_month(scope, currency: currency)
    )
    |> assign(:current_month_label, month_label(Date.utc_today()))
  end

  # Amounts roll up into the category groups; the ring shows the top level.
  # `show_in_diagrams` keeps a category out of the ring only.
  defp breakdown(tree, rows, prev_rows) do
    amounts = Map.new(rows, &{&1.id, &1.total})
    ring_rows = CategoryGroups.rows_with_totals(tree, Map.drop(amounts, hidden_in_diagrams(tree)))

    %{
      total: Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.total, &2)),
      category_rows: CategoryGroups.rows_with_totals(tree, amounts),
      prev_totals:
        tree
        |> CategoryGroups.rows_with_totals(Map.new(prev_rows, &{&1.id, &1.total}))
        |> Map.new(&{{&1.kind, &1.id}, &1.total}),
      # A category whose refunds outweigh its expenses has no slice.
      ring: ring(for(row <- ring_rows, row.depth == 0, Decimal.gt?(row.total, 0), do: row))
    }
  end

  ## Periods

  # Calendar period containing `date`. A running period ends today.
  defp period_range(period, %Date{} = date) do
    from =
      case period do
        :month -> Date.beginning_of_month(date)
        :quarter -> Date.new!(date.year, div(date.month - 1, 3) * 3 + 1, 1)
        :year -> Date.new!(date.year, 1, 1)
      end

    to = from |> Date.shift(month: period_months(period) - 1) |> Date.end_of_month()
    {from, Enum.min([to, Date.utc_today()], Date)}
  end

  defp period_months(:month), do: 1
  defp period_months(:quarter), do: 3
  defp period_months(:year), do: 12

  # Calendar periods compare with the period before, cut to the same length
  # while the current one is still running (1.–2. Dez. vs. 1.–2. Nov.).
  defp previous_period(:custom, from, to), do: previous_period(from, to)

  defp previous_period(period, from, to) do
    months = -period_months(period)
    prev_from = Date.shift(from, month: months)

    prev_to =
      if to == Date.end_of_month(to),
        do: to |> Date.shift(month: months) |> Date.end_of_month(),
        else: Date.shift(to, month: months)

    {prev_from, prev_to}
  end

  # Previous period of equal length, ending the day before `from`.
  # For from=2026-02-01, to=2026-02-28 (28 days inclusive) →
  # prev_from=2026-01-04, prev_to=2026-01-31 (28 days inclusive).
  defp previous_period(%Date{} = from, %Date{} = to) do
    days = Date.diff(to, from)
    prev_to = Date.add(from, -1)
    prev_from = Date.add(prev_to, -days)
    {prev_from, prev_to}
  end

  defp period_label(:month, from, _to), do: "#{Enum.at(@months, from.month - 1)} #{from.year}"

  defp period_label(:quarter, from, _to),
    do: "#{div(from.month - 1, 3) + 1}. Quartal #{from.year}"

  defp period_label(:year, from, _to), do: "#{from.year}"
  defp period_label(:custom, from, to), do: format_period(from, to)

  defp running?(to), do: Date.compare(to, Date.utc_today()) != :lt

  ## Accounts

  # Select options: account groups (incl. subgroups) and single accounts.
  # Values are "group-<id>" / "account-<id>", "" means all bookings.
  defp account_options(scope) do
    groups = for {label, id} <- AccountGroups.group_options(scope), do: {label, "group-#{id}"}
    accounts = for a <- Accounts.list_accounts(scope), do: {a.name, "account-#{a.id}"}

    Enum.reject([{"Kontogruppen", groups}, {"Konten", accounts}], fn {_, opts} -> opts == [] end)
  end

  defp selected_account_ids(scope, "group-" <> id) do
    case Integer.parse(id) do
      {id, ""} -> AccountGroups.account_ids(scope, id)
      _ -> nil
    end
  end

  defp selected_account_ids(_scope, "account-" <> id) do
    case Integer.parse(id) do
      {id, ""} -> [id]
      _ -> nil
    end
  end

  defp selected_account_ids(_scope, _), do: nil

  ## Charts

  defp hidden_in_diagrams(%{groups: groups, categories: categories}) do
    Enum.flat_map(groups, &hidden_in_diagrams/1) ++
      for(category <- categories, not category.show_in_diagrams, do: category.id)
  end

  defp hidden_in_diagrams(%{children: children, categories: categories}) do
    Enum.flat_map(children, &hidden_in_diagrams/1) ++
      for(category <- categories, not category.show_in_diagrams, do: category.id)
  end

  # Ring segments as stroke dashes on one circle: each segment starts where
  # the previous ended, with a small gap. Beyond the first few the rest is
  # folded into "Weitere".
  defp ring([]), do: %{segments: [], total: Decimal.new(0), radius: @ring_radius}

  defp ring(rows) do
    {top, rest} = Enum.split(rows, @ring_segments)

    entries =
      top
      |> Enum.zip(@ring_palette)
      |> Enum.map(fn {row, color} -> %{name: row.name, total: row.total, color: color} end)

    entries =
      if rest == [],
        do: entries,
        else:
          entries ++
            [
              %{
                name: "Weitere",
                total: Enum.reduce(rest, Decimal.new(0), &Decimal.add(&1.total, &2)),
                color: "var(--text-muted)"
              }
            ]

    total = Enum.reduce(entries, Decimal.new(0), &Decimal.add(&1.total, &2))
    circumference = 2 * :math.pi() * @ring_radius
    gap = if length(entries) > 1, do: 3.0, else: 0.0

    {segments, _offset} =
      Enum.map_reduce(entries, 0.0, fn entry, offset ->
        length = Decimal.to_float(Decimal.div(entry.total, total)) * circumference

        segment =
          Map.merge(entry, %{
            dash: "#{round1(max(length - gap, 0.5))} #{round1(circumference)}",
            offset: round1(-offset)
          })

        {segment, offset + length}
      end)

    %{segments: segments, total: total, radius: @ring_radius}
  end

  # Twelve month slots (zero-filled) up to the period's last month; bars
  # inside the selected period are highlighted.
  defp cashflow_bars(rows, from, to) do
    by_month = Map.new(rows, &{&1.month, &1})
    last = Date.beginning_of_month(to)
    months = for i <- (@cashflow_months - 1)..0//-1, do: Date.shift(last, month: -i)
    zero = Decimal.new(0)

    values =
      Enum.map(months, fn month ->
        row = Map.get(by_month, month, %{income: zero, expenses: zero})
        {month, Decimal.to_float(row.income), Decimal.to_float(row.expenses)}
      end)

    max = values |> Enum.flat_map(fn {_, i, e} -> [i, e] end) |> Enum.max(fn -> 0.0 end)
    scale = if max > 0, do: 120 / max, else: 0

    values
    |> Enum.with_index()
    |> Enum.map(fn {{month, income, expenses}, index} ->
      %{
        month: month,
        label: month |> month_name() |> String.first(),
        x: index * 40,
        income: round1(income * scale),
        expenses: round1(expenses * scale),
        selected?:
          Date.compare(Date.end_of_month(month), from) != :lt and Date.compare(month, to) != :gt
      }
    end)
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  ## Formatting

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp savings_rate(net, income) do
    if Decimal.gt?(income, 0),
      do: net |> Decimal.div(income) |> Decimal.mult(100) |> Decimal.round(1),
      else: nil
  end

  # Delta% with sign. Returns nil for "no comparison possible" (previous = 0).
  defp delta_percent(%Decimal{} = current, %Decimal{} = previous) do
    if Decimal.equal?(previous, 0) do
      nil
    else
      diff = Decimal.sub(current, previous)
      pct = Decimal.div(diff, Decimal.abs(previous)) |> Decimal.mult(100)
      Decimal.round(pct, 1)
    end
  end

  defp delta_label(nil), do: "—"
  defp delta_label(%Decimal{} = pct), do: format_signed_pct(pct)

  defp format_signed_pct(%Decimal{} = pct) do
    sign = if Decimal.negative?(pct), do: "−", else: "+"
    "#{sign}#{pct |> Decimal.abs() |> format_pct()}"
  end

  defp format_pct(%Decimal{} = pct),
    do: "#{pct |> Decimal.to_string(:normal) |> String.replace(".", ",")} %"

  # For metrics where "more = good" (income, net), a rise is green.
  # For "more = bad" (expenses), a rise is red. `direction` flips it.
  defp delta_class(nil, _direction), do: "text-muted"

  defp delta_class(%Decimal{} = pct, :good_when_up) do
    cond do
      Decimal.positive?(pct) -> "text-[var(--positive)]"
      Decimal.negative?(pct) -> "text-[var(--negative)]"
      true -> "text-muted"
    end
  end

  defp delta_class(%Decimal{} = pct, :good_when_down) do
    cond do
      Decimal.positive?(pct) -> "text-[var(--negative)]"
      Decimal.negative?(pct) -> "text-[var(--positive)]"
      true -> "text-muted"
    end
  end

  defp row_delta(row, prev_totals) do
    delta_percent(row.total, Map.get(prev_totals, {row.kind, row.id}, Decimal.new(0)))
  end

  defp ring_color(ring, name) do
    Enum.find_value(ring.segments, fn segment -> segment.name == name && segment.color end)
  end

  defp share(%Decimal{} = part, %Decimal{} = whole) do
    if Decimal.gt?(whole, 0),
      do:
        part
        |> Decimal.div(whole)
        |> Decimal.mult(100)
        |> Decimal.to_float()
        |> min(100.0)
        |> max(0.0),
      else: 0
  end

  defp month_name(%Date{month: month}), do: Enum.at(@months, month - 1)

  defp month_label(%Date{} = d), do: "#{month_name(d)} #{d.year}"

  defp format_period(%Date{} = from, %Date{} = to) do
    "#{Calendar.strftime(from, "%d.%m.%Y")} – #{Calendar.strftime(to, "%d.%m.%Y")}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <p class="text-[13px] text-muted">Auswertungen</p>
          <div class="mt-0.5 flex items-center gap-3">
            <h1 id="report-period" class="text-3xl font-bold tracking-tight text-strong">
              {period_label(@period, @from_date, @to_date)}
            </h1>
            <div :if={@period != :custom} class="flex gap-1.5 print:hidden">
              <button
                type="button"
                id="period-prev"
                phx-click="step"
                phx-value-dir="-1"
                aria-label="Vorheriger Zeitraum"
                class={step_class()}
              >
                <.icon name="hero-chevron-left-mini" class="size-4" />
              </button>
              <button
                type="button"
                id="period-next"
                phx-click="step"
                phx-value-dir="1"
                disabled={running?(@to_date)}
                aria-label="Nächster Zeitraum"
                class={step_class()}
              >
                <.icon name="hero-chevron-right-mini" class="size-4" />
              </button>
            </div>
          </div>
        </div>

        <div class="flex flex-wrap items-center gap-2 print:hidden">
          <div id="period-switch" class="inline-flex rounded-[10px] bg-[var(--bg-soft)] p-0.5 text-xs">
            <button
              :for={{value, label} <- [{"month", "Monat"}, {"quarter", "Quartal"}, {"year", "Jahr"}]}
              type="button"
              id={"period-#{value}"}
              phx-click="set_period"
              phx-value-period={value}
              aria-pressed={to_string(Atom.to_string(@period) == value)}
              class={[
                "rounded-lg px-3 py-1 transition",
                if(Atom.to_string(@period) == value,
                  do: "bg-[var(--bg-elevated)] font-medium text-strong shadow-sm",
                  else: "text-muted hover:text-strong"
                )
              ]}
            >
              {label}
            </button>
          </div>
          <button
            type="button"
            id="toggle-report-filter"
            phx-click={JS.toggle_class("hidden", to: "#report-filter")}
            class={[
              pill_class(),
              (@period == :custom or @account_filter != "") && "text-[var(--accent)]!"
            ]}
          >
            <.icon name="hero-adjustments-horizontal-mini" class="size-4" /> Filter
          </button>
          <.link navigate={~p"/reports/accounts"} class={pill_class()}>Kontostände</.link>
          <.print_button />
        </div>
      </div>

      <form
        id="report-filter"
        phx-change="filter"
        class={[
          "grid grid-cols-2 gap-3 rounded-2xl bg-[var(--bg-elevated)] p-4 shadow-[var(--card-shadow)] sm:grid-cols-4",
          (@period != :custom and @account_filter == "") && "hidden"
        ]}
      >
        <label class="text-xs text-muted">
          Von
          <input
            type="date"
            name="from"
            value={Date.to_iso8601(@from_date)}
            class={[field_class(), "mt-1 block w-full"]}
            required
          />
        </label>
        <label class="text-xs text-muted">
          Bis
          <input
            type="date"
            name="to"
            value={Date.to_iso8601(@to_date)}
            class={[field_class(), "mt-1 block w-full"]}
            required
          />
        </label>
        <label :if={@account_options != []} class="text-xs text-muted">
          Konten
          <select id="report-accounts" name="accounts" class={[field_class(), "mt-1 block w-full"]}>
            {Phoenix.HTML.Form.options_for_select(
              [{"Alle Konten", ""} | @account_options],
              @account_filter
            )}
          </select>
        </label>
        <label :if={length(@currency_options) > 1} class="text-xs text-muted">
          Währung
          <select id="report-currency" name="currency" class={[field_class(), "mt-1 block w-full"]}>
            {Phoenix.HTML.Form.options_for_select(@currency_options, @currency)}
          </select>
        </label>
      </form>

      <%!-- Period comparison: three figures with the change against the
            previous period (see previous_period/3). --%>
      <section id="period-summary" class="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <.stat_card
          label="Einnahmen"
          value={Format.amount(@income, @currency)}
          delta={delta_label(delta_percent(@income, @prev_income))}
          delta_class={delta_class(delta_percent(@income, @prev_income), :good_when_up)}
          previous={Format.amount(@prev_income, @currency)}
        />
        <.stat_card
          label="Ausgaben"
          value={Format.amount(@expenses, @currency)}
          delta={delta_label(delta_percent(@expenses, @prev_expenses))}
          delta_class={delta_class(delta_percent(@expenses, @prev_expenses), :good_when_down)}
          previous={Format.amount(@prev_expenses, @currency)}
        />
        <.stat_card
          label="Netto"
          value={Format.amount(@net, @currency)}
          delta={delta_label(delta_percent(@net, @prev_net))}
          delta_class={delta_class(delta_percent(@net, @prev_net), :good_when_up)}
          previous={Format.amount(@prev_net, @currency)}
          note={@savings_rate && "Sparquote #{format_pct(@savings_rate)}"}
        />
      </section>

      <p class="px-1 text-xs text-muted">
        Vergleich mit {format_period(@prev_from, @prev_to)}
      </p>

      <section id="cashflow" class="surface-panel p-6">
        <div class="flex items-baseline justify-between gap-3">
          <h2 class="text-[15px] font-semibold tracking-tight text-strong">Letzte 12 Monate</h2>
          <div class="flex gap-3 text-xs text-muted">
            <span class="inline-flex items-center gap-1.5">
              <span class="size-2 rounded-full bg-[var(--accent)] opacity-30" /> Einnahmen
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="size-2 rounded-full bg-[var(--accent)]" /> Ausgaben
            </span>
          </div>
        </div>
        <p :if={@cashflow_empty?} class="py-10 text-center text-[13px] text-muted">
          Noch keine Buchungen in den letzten 12 Monaten.
        </p>
        <svg
          :if={not @cashflow_empty?}
          id="cashflow-chart"
          viewBox="0 0 480 150"
          class="mx-auto mt-4 h-auto w-full max-w-xl"
          role="img"
          aria-label="Einnahmen und Ausgaben je Monat"
        >
          <g :for={bar <- @cashflow} data-month={Date.to_iso8601(bar.month)}>
            <rect
              x={bar.x + 6}
              y={128 - bar.income}
              width="13"
              height={max(bar.income, 1)}
              rx="3"
              fill="var(--accent)"
              opacity={if(bar.selected?, do: "0.35", else: "0.15")}
            >
              <title>{month_label(bar.month)}</title>
            </rect>
            <rect
              x={bar.x + 21}
              y={128 - bar.expenses}
              width="13"
              height={max(bar.expenses, 1)}
              rx="3"
              fill="var(--accent)"
              opacity={if(bar.selected?, do: "1", else: "0.5")}
            >
              <title>{month_label(bar.month)}</title>
            </rect>
            <text
              x={bar.x + 20}
              y="146"
              text-anchor="middle"
              font-size="11"
              fill={if(bar.selected?, do: "var(--text-strong)", else: "var(--text-muted)")}
              font-weight={if(bar.selected?, do: "600", else: "400")}
            >
              {bar.label}
            </text>
          </g>
        </svg>
      </section>

      <div class={[
        "grid gap-4 lg:items-start",
        @budgets != [] && "lg:grid-cols-[minmax(0,1.15fr)_minmax(0,1fr)]"
      ]}>
        <div class="space-y-4">
          <.category_breakdown
            id="expenses"
            row_prefix="expense"
            title="Ausgaben nach Kategorie"
            empty="Keine Ausgaben im gewählten Zeitraum."
            total_label="Ausgegeben"
            rows={@rows}
            total={@expenses}
            category_rows={@category_rows}
            ring={@ring}
            prev_totals={@prev_totals}
            currency={@currency}
            good_when={:good_when_down}
          />
          <.category_breakdown
            id="income"
            row_prefix="income"
            title="Einnahmen nach Kategorie"
            empty="Keine Einnahmen im gewählten Zeitraum."
            total_label="Eingenommen"
            rows={@income_rows}
            total={@income_breakdown.total}
            category_rows={@income_breakdown.category_rows}
            ring={@income_breakdown.ring}
            prev_totals={@income_breakdown.prev_totals}
            currency={@currency}
            good_when={:good_when_up}
          />
        </div>

        <div class="space-y-4">
          <%!-- Budgets: current period per category (month, quarter or year),
                independent of the period above. Hidden entirely when no
                category has a budget or all are hidden from reports. --%>
          <section :if={@budgets != []} id="budgets" class="surface-panel px-6 py-5">
            <div class="flex items-baseline justify-between">
              <h2 class="text-[15px] font-semibold tracking-tight text-strong">
                Budgets <span class="text-xs font-normal text-muted">· laufender Zeitraum</span>
              </h2>
              <.link
                navigate={~p"/categories"}
                class="text-[13px] text-[var(--accent)] hover:underline"
              >
                Verwalten
              </.link>
            </div>
            <div class="mt-2 divide-y divide-[var(--border-faint)]">
              <.budget_row :for={b <- @budget_rows} budget={b} />
            </div>
          </section>
        </div>
      </div>

      <%!-- Top counterparties for the selected period. --%>
      <section :if={@counterparties != []} id="top-counterparties" class="surface-panel px-6 py-5">
        <h2 class="text-[15px] font-semibold tracking-tight text-strong">Top-Empfänger</h2>
        <ul class="mt-2 divide-y divide-[var(--border-faint)] text-[13px]">
          <li :for={cp <- @counterparties} class="flex items-center gap-3 py-2.5">
            <span class="min-w-0 flex-1 truncate font-medium text-strong">{cp.counterparty}</span>
            <span class="hidden text-xs tabular-nums text-muted sm:inline">
              {cp.count} {ngettext("Buchung", "Buchungen", cp.count)}
            </span>
            <span class="w-28 text-right font-medium tabular-nums text-strong">
              {Format.amount(cp.total, @currency)}
            </span>
          </li>
        </ul>
      </section>

      <%!-- Things worth a look: category spikes of the last complete month,
            single bookings far above their usual amount and the projection
            of the running month. --%>
      <section
        :if={
          @anomalies != [] or @booking_anomalies != [] or
            (@forecast.forecast != nil and not Decimal.equal?(@forecast.current, 0))
        }
        id="insights"
        class="surface-panel px-6 py-4"
      >
        <h2 class="text-[15px] font-semibold tracking-tight text-strong">Aufgefallen</h2>
        <ul class="mt-2 divide-y divide-[var(--border-faint)] text-[13px] text-strong">
          <li
            :if={@forecast.forecast != nil and not Decimal.equal?(@forecast.current, 0)}
            id="forecast"
            class="flex items-start gap-3 py-3"
          >
            <.insight_icon icon="hero-presentation-chart-line" color="#0a84ff" />
            <span class="flex-1">
              <strong>Prognose {@current_month_label}:</strong>
              voraussichtlich {Format.amount(@forecast.forecast, @currency)} Ausgaben.
              <span class="text-muted">
                Tag {@forecast.days_elapsed} von {@forecast.days_total}, bislang {Format.amount(
                  @forecast.current,
                  @currency
                )}.
              </span>
            </span>
          </li>
        </ul>
        <ul
          :if={@anomalies != []}
          id="anomalies"
          class="divide-y divide-[var(--border-faint)] border-t border-[var(--border-faint)] text-[13px] text-strong"
        >
          <li :for={a <- @anomalies}>
            <.link
              navigate={~p"/transactions?#{anomaly_filter_params(a)}"}
              class="flex items-start gap-3 py-3 transition hover:opacity-80"
            >
              <.insight_icon icon="hero-arrow-trending-up" color={severity_color(a.severity)} />
              <span class="flex-1">
                <strong>{a.group.name} +{round(a.delta_pct)} %</strong>
                im {month_label(a.comparison_month)}: {Format.amount(a.comparison_spend, @currency)}
                <span class="text-muted">
                  statt Ø {Format.amount(a.baseline_avg, @currency)} · {severity_label(a.severity)}
                </span>
              </span>
            </.link>
          </li>
        </ul>
        <%!-- Single bookings far above what the same counterparty usually
              charges. Complements the category view above: an insurance
              premium that doubled moves one booking, not the monthly total. --%>
        <ul
          :if={@booking_anomalies != []}
          id="booking-anomalies"
          class="divide-y divide-[var(--border-faint)] border-t border-[var(--border-faint)] text-[13px] text-strong"
        >
          <li :for={a <- @booking_anomalies}>
            <.link
              navigate={~p"/transactions?#{booking_filter_params(a)}"}
              class="flex items-start gap-3 py-3 transition hover:opacity-80"
            >
              <.insight_icon icon="hero-bolt" color={severity_color(a.severity)} />
              <span class="flex-1">
                <strong>{a.counterparty} +{round(a.delta_pct)} %</strong>
                ungewöhnlich teuer: {Format.amount(a.amount, @currency)}
                <span class="text-muted">
                  statt Ø {Format.amount(a.median_amount, @currency)} · {Calendar.strftime(
                    a.transaction.booking_date,
                    "%d.%m.%Y"
                  )} · {severity_label(a.severity)}
                </span>
              </span>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  # Categories of one direction (expenses or income) as a ring of the top
  # level plus the full tree with change against the previous period.
  attr :id, :string, required: true
  attr :row_prefix, :string, required: true
  attr :title, :string, required: true
  attr :empty, :string, required: true
  attr :total_label, :string, required: true
  attr :rows, :list, required: true
  attr :total, :any, required: true
  attr :category_rows, :list, required: true
  attr :ring, :map, required: true
  attr :prev_totals, :map, required: true
  attr :currency, :string, required: true
  attr :good_when, :atom, required: true, values: [:good_when_up, :good_when_down]

  defp category_breakdown(assigns) do
    ~H"""
    <section id={@id} class="surface-panel p-6">
      <h2 class="text-[15px] font-semibold tracking-tight text-strong">
        {@title}
      </h2>

      <p :if={@rows == []} class="py-10 text-center text-[13px] text-muted">
        {@empty}
      </p>

      <div
        :if={@rows != []}
        class="mt-4 flex flex-col items-center gap-8 sm:flex-row sm:items-start"
      >
        <div class="relative size-52 shrink-0">
          <svg
            id={"#{@id}-chart"}
            viewBox="0 0 200 200"
            class="size-full -rotate-90"
            role="img"
            aria-label={@title}
          >
            <circle
              :if={@ring.segments == []}
              cx="100"
              cy="100"
              r={@ring.radius}
              fill="none"
              stroke="var(--bg-soft)"
              stroke-width="16"
            />
            <circle
              :for={segment <- @ring.segments}
              data-category={segment.name}
              cx="100"
              cy="100"
              r={@ring.radius}
              fill="none"
              stroke={segment.color}
              stroke-width="16"
              stroke-dasharray={segment.dash}
              stroke-dashoffset={segment.offset}
            >
              <title>{segment.name}: {Format.amount(segment.total, @currency)}</title>
            </circle>
          </svg>
          <div class="absolute inset-0 grid place-content-center text-center">
            <span class="text-xs text-muted">{@total_label}</span>
            <span class="text-2xl font-semibold tracking-tight tabular-nums text-strong">
              {Format.amount(@total, @currency)}
            </span>
          </div>
        </div>

        <ul class="w-full min-w-0 flex-1">
          <li
            :for={row <- @category_rows}
            id={"#{@row_prefix}-#{row.kind}-#{row.id || "none"}"}
            data-depth={row.depth}
            class="tree-indent py-2"
            style={indent(row.depth)}
          >
            <div class="flex items-baseline gap-2 text-[13px]">
              <span class="flex min-w-0 flex-1 items-center gap-2">
                <span
                  :if={row.depth == 0}
                  class="size-2 shrink-0 rounded-full"
                  style={"background: #{ring_color(@ring, row.name) || "var(--text-muted)"}"}
                />
                <.link
                  :if={row.kind == :category and row.id}
                  navigate={~p"/reports/categories/#{row.id}"}
                  class={[
                    "truncate text-strong hover:text-[var(--accent)]",
                    row.depth == 0 && "font-medium"
                  ]}
                >
                  {row.name}
                </.link>
                <span
                  :if={row.kind != :category or is_nil(row.id)}
                  class={["truncate text-strong", row.kind == :group && "font-semibold"]}
                >
                  {row.name}
                </span>
              </span>
              <span class="font-medium tabular-nums text-strong">
                {Format.amount(row.total, @currency)}
              </span>
              <span class={[
                "w-16 text-right text-[11px] tabular-nums",
                delta_class(row_delta(row, @prev_totals), @good_when)
              ]}>
                {delta_label(row_delta(row, @prev_totals))}
              </span>
            </div>
            <div :if={row.depth == 0} class="mt-1.5 h-1 rounded-full bg-[var(--bg-soft)]">
              <div
                class="h-full rounded-full"
                style={"width: #{share(row.total, @total)}%; background: #{ring_color(@ring, row.name) || "var(--text-muted)"}"}
              />
            </div>
          </li>
          <li class="flex justify-between border-t border-[var(--border-faint)] pt-2.5 text-[13px] font-semibold text-strong">
            <span>Gesamt</span>
            <span class="tabular-nums">{Format.amount(@total, @currency)}</span>
          </li>
        </ul>
      </div>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :delta, :string, required: true
  attr :delta_class, :string, required: true
  attr :previous, :string, required: true
  attr :note, :string, default: nil

  defp stat_card(assigns) do
    ~H"""
    <div class="surface-panel p-6">
      <div class="text-xs font-medium text-muted">{@label}</div>
      <div class="mt-2 text-2xl font-semibold tracking-tight tabular-nums text-strong">{@value}</div>
      <div class="mt-2 flex flex-wrap items-baseline gap-x-2 gap-y-1 text-xs">
        <span class={["font-medium tabular-nums", @delta_class]}>{@delta}</span>
        <span class="tabular-nums text-muted">vorher {@previous}</span>
        <span :if={@note} class="tabular-nums text-muted">· {@note}</span>
      </div>
    </div>
    """
  end

  attr :icon, :string, required: true
  attr :color, :string, required: true

  defp insight_icon(assigns) do
    ~H"""
    <span
      class="grid size-7 shrink-0 place-items-center rounded-lg"
      style={"background: color-mix(in srgb, #{@color} 15%, transparent); color: #{@color}"}
    >
      <.icon name={@icon} class="size-4" />
    </span>
    """
  end

  attr :budget, :map, required: true

  # A budget row's currency is the category currency. Group rows carry no
  # group struct, so fall back to EUR — every child shares the report currency
  # (rows of other currencies never reach this component).
  defp budget_currency(%{kind: :category, budget: %{group: %{currency: currency}}}),
    do: currency || "EUR"

  defp budget_currency(_row), do: "EUR"

  defp budget_row(assigns) do
    assigns = assign(assigns, :currency, budget_currency(assigns.budget))

    ~H"""
    <div
      id={"budget-#{@budget.kind}-#{@budget.id}"}
      class="tree-indent py-2.5"
      style={indent(@budget.depth)}
    >
      <div class="flex items-baseline justify-between gap-3 text-[13px]">
        <span class={[
          "inline-flex min-w-0 items-center gap-2 truncate text-strong",
          if(@budget.kind == :group, do: "font-semibold", else: "font-medium")
        ]}>
          <span
            :if={@budget.kind == :category and @budget.budget.group.color}
            class="size-2 shrink-0 rounded-full"
            style={"background-color: #{@budget.budget.group.color}"}
          />
          {@budget.name}
          <span :if={@budget.budget_interval} class="text-xs font-normal text-muted">
            {TransactionGroup.budget_interval_label(@budget.budget_interval)}
          </span>
        </span>
        <span :if={@budget.budget_amount} class="whitespace-nowrap tabular-nums text-muted">
          {Format.amount(@budget.current_spend, @currency)} / {Format.amount(
            @budget.budget_amount,
            @currency
          )}
        </span>
      </div>
      <div :if={@budget.budget_amount} class="mt-1.5 flex items-center gap-3">
        <div class="h-1.5 flex-1 overflow-hidden rounded-full bg-[var(--bg-soft)]">
          <div
            class={["h-full rounded-full transition-[width]", bar_color(@budget.progress_pct)]}
            style={"width: #{min(@budget.progress_pct, 100)}%"}
          />
        </div>
        <span class={[
          "w-12 text-right text-xs font-medium tabular-nums",
          percent_text_color(@budget.progress_pct)
        ]}>
          {format_progress(@budget.progress_pct)}
        </span>
      </div>
    </div>
    """
  end

  defp pill_class do
    "inline-flex cursor-pointer items-center gap-1.5 rounded-full bg-[var(--bg-soft)] px-3.5 py-1.5 " <>
      "text-[13px] font-medium text-strong transition hover:bg-[var(--border-strong)] active:scale-[0.98]"
  end

  defp step_class do
    "grid size-8 cursor-pointer place-items-center rounded-full bg-[var(--bg-soft)] text-muted transition " <>
      "hover:text-strong disabled:cursor-not-allowed disabled:opacity-40"
  end

  defp field_class do
    "rounded-[10px] border-0 bg-[var(--bg-soft)] px-3 py-1.5 text-[13px] text-strong " <>
      "focus:outline-none focus:ring-2 focus:ring-[var(--accent-ring)]"
  end

  defp indent(depth), do: "--depth: #{depth}"

  defp bar_color(pct) when pct >= 100, do: "bg-error"
  defp bar_color(pct) when pct >= 75, do: "bg-warning"
  defp bar_color(_), do: "bg-success"

  defp percent_text_color(pct) when pct >= 100, do: "text-error"
  defp percent_text_color(pct) when pct >= 75, do: "text-warning"
  defp percent_text_color(_), do: "text-muted"

  defp format_progress(pct) when is_float(pct), do: "#{round(pct)} %"

  defp severity_color(:high), do: "#ff375f"
  defp severity_color(:medium), do: "#ff9f0a"

  defp severity_label(:high), do: "hoch"
  defp severity_label(:medium), do: "mittel"

  # URL params that filter `/transactions` down to the exact group + month
  # the anomaly applies to. Date range = comparison month (whole calendar month).
  defp anomaly_filter_params(anomaly) do
    month_start = anomaly.comparison_month
    month_end = Date.end_of_month(month_start)

    %{
      group_id: anomaly.group.id,
      from: Date.to_iso8601(month_start),
      to: Date.to_iso8601(month_end)
    }
  end

  # There is no per-booking detail page; the transaction list is the honest
  # target. Search by the counterparty text and widen the date range around
  # the flagged booking, so the row is on screen without a second filter step.
  defp booking_filter_params(anomaly) do
    date = anomaly.transaction.booking_date

    %{
      q: anomaly.transaction.payee || anomaly.transaction.payer || anomaly.counterparty,
      from: Date.to_iso8601(Date.add(date, -7)),
      to: Date.to_iso8601(Date.add(date, 7))
    }
  end
end
