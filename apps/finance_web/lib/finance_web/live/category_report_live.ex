defmodule FinanceWeb.CategoryReportLive do
  use FinanceWeb, :live_view

  alias Finance.Reports
  alias Finance.TransactionGroup

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {category_id, ""} ->
        today = Date.utc_today()
        from = today |> Date.beginning_of_month() |> Date.shift(month: -11)

        {:ok,
         socket
         |> assign(:category_id, category_id)
         |> assign(:from_date, from)
         |> assign(:to_date, today)
         |> load_data()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/reports")}
    end
  end

  @impl true
  def handle_event("filter", %{"from" => from_param, "to" => to_param}, socket) do
    from = parse_date(from_param) || socket.assigns.from_date
    to = parse_date(to_param) || socket.assigns.to_date
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}

    {:noreply,
     socket
     |> assign(:from_date, from)
     |> assign(:to_date, to)
     |> load_data()}
  end

  defp load_data(socket) do
    report =
      Reports.category_report(
        socket.assigns.current_scope,
        socket.assigns.category_id,
        socket.assigns.from_date,
        socket.assigns.to_date
      )

    socket
    |> assign(:report, report)
    |> assign(:currency, report.currency)
    |> assign(
      :chart,
      chart(report.series, TransactionGroup.budget_monthly_share(report.category))
    )
  end

  @chart_width 1000
  @chart_height 220

  # Monthly bars (spending strong, income faint) with the monthly budget share
  # as a dashed rule; the scale always includes the budget so the line stays
  # in view even in quiet months.
  defp chart(series, monthly_budget) do
    budget = monthly_budget && Decimal.to_float(monthly_budget)

    values =
      for row <- series,
          do: {row.month, Decimal.to_float(row.expenses), Decimal.to_float(row.income)}

    max =
      values
      |> Enum.flat_map(fn {_month, expenses, income} -> [expenses, income] end)
      |> Enum.concat(List.wrap(budget))
      |> Enum.max(fn -> 0.0 end)

    scale = if max > 0, do: (@chart_height - 24) / max, else: 0
    slot = @chart_width / max(length(values), 1)
    bar = min(slot * 0.3, 18)

    %{
      width: @chart_width,
      height: @chart_height,
      baseline: @chart_height - 20,
      budget: budget,
      budget_y: budget && round1(@chart_height - 20 - budget * scale),
      bars:
        values
        |> Enum.with_index()
        |> Enum.map(fn {{month, expenses, income}, index} ->
          center = index * slot + slot / 2

          %{
            month: month,
            label: short_month(month),
            center: round1(center),
            width: round1(bar),
            expenses_x: round1(center - bar - 1),
            expenses_h: round1(expenses * scale),
            income_x: round1(center + 1),
            income_h: round1(income * scale)
          }
        end)
    }
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  defp short_month(%Date{month: month}),
    do: Enum.at(~w(Jan Feb Mär Apr Mai Jun Jul Aug Sep Okt Nov Dez), month - 1)

  defp budget_line_label(category) do
    share = TransactionGroup.budget_monthly_share(category)
    label = TransactionGroup.budget_interval_label(category.budget_interval)

    currency = category.currency || "EUR"

    if category.budget_interval == "monthly" do
      "Monatsbudget #{Format.amount(share, currency)}"
    else
      "Monatsanteil #{Format.amount(share, currency)} (Budget #{Format.amount(category.budget_amount, currency)} #{label})"
    end
  end

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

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

  defp delta_label(%Decimal{} = pct) do
    sign = if Decimal.negative?(pct), do: "", else: "+"
    "#{sign}#{Decimal.to_string(pct, :normal)} %"
  end

  # Expenses going up is bad, income going up is good.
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

  defp month_label(%Date{} = date) do
    months = ~w(Jan Feb Mär Apr Mai Jun Jul Aug Sep Okt Nov Dez)
    "#{Enum.at(months, date.month - 1)} #{date.year}"
  end

  defp format_period(%Date{} = from, %Date{} = to) do
    "#{Calendar.strftime(from, "%d.%m.%Y")} – #{Calendar.strftime(to, "%d.%m.%Y")}"
  end

  defp group_label(%{category_group: nil}), do: "Ohne Kategoriegruppe"
  defp group_label(%{category_group: %{name: name}}), do: name

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        {@report.category.name}
        <:subtitle>Kategoriebericht · {group_label(@report.category)}</:subtitle>
        <:actions>
          <div class="flex items-center gap-2">
            <.print_button />
            <.link
              navigate={~p"/reports"}
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Auswertungen
            </.link>
          </div>
        </:actions>
      </.header>

      <form
        id="category-report-filter"
        phx-change="filter"
        class="grid grid-cols-2 gap-3 rounded-2xl bg-[var(--bg-elevated)] p-4 shadow-[var(--card-shadow)]"
      >
        <label class="text-sm text-base-content/70">
          Von
          <input
            type="date"
            name="from"
            value={Date.to_iso8601(@from_date)}
            class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            required
          />
        </label>
        <label class="text-sm text-base-content/70">
          Bis
          <input
            type="date"
            name="to"
            value={Date.to_iso8601(@to_date)}
            class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            required
          />
        </label>
      </form>

      <section id="category-summary" class="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <.stat_card
          label="Ausgaben"
          value={Format.amount(@report.expenses, @currency)}
          delta={delta_label(delta_percent(@report.expenses, @report.prev_expenses))}
          delta_class={
            delta_class(delta_percent(@report.expenses, @report.prev_expenses), :good_when_down)
          }
          previous={Format.amount(@report.prev_expenses, @currency)}
        />
        <.stat_card
          label="Einnahmen"
          value={Format.amount(@report.income, @currency)}
          delta={delta_label(delta_percent(@report.income, @report.prev_income))}
          delta_class={delta_class(delta_percent(@report.income, @report.prev_income), :good_when_up)}
          previous={Format.amount(@report.prev_income, @currency)}
        />
        <.stat_card
          label="Netto"
          value={Format.amount(@report.net, @currency)}
          delta={delta_label(delta_percent(@report.net, @report.prev_net))}
          delta_class={delta_class(delta_percent(@report.net, @report.prev_net), :good_when_up)}
          previous={Format.amount(@report.prev_net, @currency)}
        />
      </section>

      <p class="px-1 text-xs text-muted">
        Vergleich mit dem vorherigen Zeitraum gleicher Länge: {format_period(
          @report.prev_from,
          @report.prev_to
        )}
      </p>

      <section class="surface-panel p-6">
        <div class="flex flex-wrap items-baseline justify-between gap-2">
          <h2 class="text-[15px] font-semibold tracking-tight text-strong">
            Verlauf
            <span class="text-xs font-normal text-muted">
              · {format_period(@report.from, @report.to)}
            </span>
          </h2>
          <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted">
            <span class="inline-flex items-center gap-1.5">
              <span class="size-2 rounded-full bg-[var(--accent)]" /> Ausgaben
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="size-2 rounded-full bg-[var(--accent)] opacity-30" /> Einnahmen
            </span>
            <span :if={@report.category.budget_amount} class="inline-flex items-center gap-1.5">
              <span class="h-0.5 w-4 rounded bg-[var(--negative)]" />
              {budget_line_label(@report.category)}
            </span>
          </div>
        </div>

        <p :if={@report.rows == []} class="py-12 text-center text-[13px] text-muted">
          Keine Buchungen in dieser Kategorie im gewählten Zeitraum.
        </p>

        <svg
          :if={@report.rows != []}
          id="category-chart"
          viewBox={"0 0 #{@chart.width} #{@chart.height}"}
          class="mt-4 h-auto w-full"
          role="img"
          aria-label="Ausgaben und Einnahmen je Monat"
        >
          <g :for={bar <- @chart.bars} data-month={Date.to_iso8601(bar.month)}>
            <rect
              x={bar.expenses_x}
              y={@chart.baseline - bar.expenses_h}
              width={bar.width}
              height={max(bar.expenses_h, 1)}
              rx="3"
              fill="var(--accent)"
            >
              <title>{month_label(bar.month)} · Ausgaben</title>
            </rect>
            <rect
              x={bar.income_x}
              y={@chart.baseline - bar.income_h}
              width={bar.width}
              height={max(bar.income_h, 1)}
              rx="3"
              fill="var(--accent)"
              opacity="0.3"
            >
              <title>{month_label(bar.month)} · Einnahmen</title>
            </rect>
            <text
              x={bar.center}
              y={@chart.height - 4}
              text-anchor="middle"
              font-size="11"
              fill="var(--text-muted)"
            >
              {bar.label}
            </text>
          </g>
          <line
            :if={@chart.budget}
            id="category-budget-line"
            data-budget={@chart.budget}
            x1="0"
            x2={@chart.width}
            y1={@chart.budget_y}
            y2={@chart.budget_y}
            stroke="var(--negative)"
            stroke-width="1.5"
            stroke-dasharray="5 5"
          />
        </svg>
      </section>

      <div
        :if={@report.rows == []}
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Keine Buchungen im gewählten Zeitraum.
      </div>

      <div
        :if={@report.rows != []}
        class="rounded-lg border border-base-300 bg-base-100 overflow-hidden"
      >
        <table id="category-transactions" class="w-full text-sm">
          <thead class="bg-base-200 text-base-content/70">
            <tr>
              <th class="px-4 py-2 text-left font-medium">Datum</th>
              <th class="px-4 py-2 text-left font-medium">Empfänger</th>
              <th class="px-4 py-2 text-left font-medium">Verwendungszweck</th>
              <th class="px-4 py-2 text-right font-medium">Betrag</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @report.rows} class="border-t border-base-300">
              <td class="px-4 py-2 whitespace-nowrap text-base-content/70">
                {Calendar.strftime(row.booking_date, "%d.%m.%Y")}
              </td>
              <td class="px-4 py-2 truncate max-w-xs">
                {row.payee || row.payer || "—"}
              </td>
              <td class="px-4 py-2 truncate max-w-md text-base-content/70">
                {row.purpose || "—"}
              </td>
              <td class="px-4 py-2 text-right font-mono tabular-nums">
                {Format.signed_amount(row.amount, @currency)}
              </td>
            </tr>
          </tbody>
          <tfoot class="bg-base-200/50 font-medium">
            <tr>
              <td colspan="3" class="px-4 py-2">Gesamt ({@report.count} Buchungen)</td>
              <td class="px-4 py-2 text-right font-mono tabular-nums">
                {Format.signed_amount(@report.net, @currency)}
              </td>
            </tr>
          </tfoot>
        </table>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :delta, :string, required: true
  attr :delta_class, :string, required: true
  attr :previous, :string, required: true

  defp stat_card(assigns) do
    ~H"""
    <div class="surface-panel p-6">
      <div class="text-xs font-medium text-muted">{@label}</div>
      <div class="mt-2 text-2xl font-semibold tracking-tight tabular-nums text-strong">{@value}</div>
      <div class="mt-2 flex items-baseline gap-2 text-xs">
        <span class={["font-medium tabular-nums", @delta_class]}>{@delta}</span>
        <span class="tabular-nums text-muted">vorher {@previous}</span>
      </div>
    </div>
    """
  end
end
