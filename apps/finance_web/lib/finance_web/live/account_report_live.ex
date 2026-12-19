defmodule FinanceWeb.AccountReportLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Reports
  alias Finance.Transactions
  alias FinanceWeb.Format

  @impl true
  def mount(_params, _session, socket) do
    today = Date.utc_today()
    from = Date.add(today, -90)

    {:ok,
     socket
     |> assign(:from_date, from)
     |> assign(:to_date, today)
     |> assign(:currency, Accounts.default_currency(socket.assigns.current_scope))
     |> assign(:currency_options, Transactions.list_currencies(socket.assigns.current_scope))
     |> load_data()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    from = parse_date(params["from"]) || socket.assigns.from_date
    to = parse_date(params["to"]) || socket.assigns.to_date
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}

    currency = Map.get(params, "currency", socket.assigns.currency)

    {:noreply,
     socket
     |> assign(:from_date, from)
     |> assign(:to_date, to)
     |> assign(:currency, currency)
     |> load_data()}
  end

  def handle_event("preset", %{"days" => days}, socket) do
    {from, to} = preset_range(days)

    {:noreply,
     socket
     |> assign(:from_date, from)
     |> assign(:to_date, to)
     |> load_data()}
  end

  def handle_event("save_calibration", %{"balance_calibration" => attrs}, socket) do
    attrs = Map.update(attrs, "balance", nil, &normalize_amount/1)

    case Reports.create_calibration(socket.assigns.current_scope, attrs) do
      {:ok, _calibration} ->
        {:noreply,
         socket
         |> put_flash(:info, "Stützpunkt gespeichert.")
         |> load_data()}

      {:error, changeset} ->
        {:noreply, assign(socket, :calibration_form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("delete_calibration", %{"id" => id}, socket) do
    :ok = Reports.delete_calibration(socket.assigns.current_scope, String.to_integer(id))

    {:noreply,
     socket
     |> put_flash(:info, "Stützpunkt gelöscht.")
     |> load_data()}
  end

  defp load_data(socket) do
    scope = socket.assigns.current_scope

    report =
      Reports.account_balances(scope, socket.assigns.from_date, socket.assigns.to_date,
        currency: socket.assigns.currency
      )

    socket
    |> assign(:report, report)
    |> assign(:chart, chart(report.rows, report.from, report.to))
    |> assign(:calibrations, Reports.list_calibrations(scope))
    |> assign(:calibration_form, to_form(Reports.change_calibration()))
  end

  # "1.234,56" (German) and "1234.56" both become "1234.56".
  defp normalize_amount(value) when is_binary(value) do
    if String.contains?(value, ","),
      do: value |> String.replace(".", "") |> String.replace(",", "."),
      else: value
  end

  defp normalize_amount(value), do: value

  defp preset_range("year") do
    today = Date.utc_today()
    {Date.new!(today.year, 1, 1), today}
  end

  defp preset_range(days) do
    today = Date.utc_today()
    {Date.add(today, -String.to_integer(days)), today}
  end

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  @chart_width 800
  @chart_height 240
  @chart_palette ~w(#0a84ff #30d158 #ff9f0a #ff375f #bf5af2 #64d2ff #ffd60a #ac8e68)

  # One step line per account: a balance only moves on booking days, so each
  # point holds until the next one and the last runs to the end of the range.
  defp chart(rows, from, to) do
    rows = Enum.reject(rows, &(&1.points == []))
    values = for row <- rows, {_date, balance} <- row.points, do: Decimal.to_float(balance)
    {min, max} = Enum.min_max(values, fn -> {0.0, 0.0} end)
    {min, max} = if min == max, do: {min - 1, max + 1}, else: {min, max}
    days = max(Date.diff(to, from), 1)

    x = fn date -> round1(Date.diff(date, from) / days * @chart_width) end
    y = fn value -> round1(8 + (@chart_height - 16) * (1 - (value - min) / (max - min))) end

    lines =
      rows
      |> Enum.zip(Stream.cycle(@chart_palette))
      |> Enum.map(fn {row, color} ->
        [{first_date, first} | rest] = row.points

        path =
          Enum.reduce(rest, "M#{x.(first_date)},#{y.(Decimal.to_float(first))}", fn {date,
                                                                                     balance},
                                                                                    acc ->
            acc <> " H#{x.(date)} V#{y.(Decimal.to_float(balance))}"
          end) <> " H#{@chart_width}"

        %{name: row.account.name, color: color, path: path}
      end)

    ticks =
      for value <- [max, (min + max) / 2, min] do
        %{y: y.(value), label: Decimal.from_float(value * 1.0) |> Decimal.round(0)}
      end

    %{
      width: @chart_width,
      height: @chart_height,
      lines: lines,
      ticks: ticks,
      from: from,
      to: to
    }
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  defp format_pct(nil), do: "—"

  defp format_pct(%Decimal{} = pct) do
    sign = if Decimal.negative?(pct), do: "", else: "+"
    value = pct |> Decimal.to_string(:normal) |> String.replace(".", ",")
    "#{sign}#{value} %"
  end

  defp change_class(%Decimal{} = change) do
    cond do
      Decimal.positive?(change) -> "text-[var(--positive)]"
      Decimal.negative?(change) -> "text-[var(--negative)]"
      true -> "text-muted"
    end
  end

  defp change_class(_), do: "text-muted"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Kontostände
        <:subtitle>Anfangs-/Endbestand, Einnahmen, Ausgaben und Saldenkurve</:subtitle>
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
        id="balance-filter"
        phx-submit="filter"
        class="flex flex-wrap items-end gap-3 rounded-2xl bg-[var(--bg-elevated)] p-4 shadow-[var(--card-shadow)]"
      >
        <div>
          <label for="balance-from" class="text-xs text-base-content/70">Von</label>
          <input
            id="balance-from"
            type="date"
            name="from"
            value={Date.to_iso8601(@from_date)}
            class="mt-1 block rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />
        </div>
        <div>
          <label for="balance-to" class="text-xs text-base-content/70">Bis</label>
          <input
            id="balance-to"
            type="date"
            name="to"
            value={Date.to_iso8601(@to_date)}
            class="mt-1 block rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />
        </div>
        <div :if={length(@currency_options) > 1}>
          <label for="balance-currency" class="text-xs text-base-content/70">Währung</label>
          <select
            id="balance-currency"
            name="currency"
            class="mt-1 block rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          >
            {Phoenix.HTML.Form.options_for_select(@currency_options, @currency)}
          </select>
        </div>
        <button
          type="submit"
          class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
        >
          Anzeigen
        </button>

        <div class="inline-flex rounded-[10px] bg-[var(--bg-soft)] p-0.5 text-xs sm:ml-auto">
          <button
            type="button"
            phx-click="preset"
            phx-value-days="30"
            class="rounded-lg px-3 py-1 text-muted transition hover:text-strong"
          >
            30 Tage
          </button>
          <button
            type="button"
            phx-click="preset"
            phx-value-days="90"
            class="rounded-lg px-3 py-1 text-muted transition hover:text-strong"
          >
            90 Tage
          </button>
          <button
            type="button"
            phx-click="preset"
            phx-value-days="365"
            class="rounded-lg px-3 py-1 text-muted transition hover:text-strong"
          >
            12 Monate
          </button>
          <button
            type="button"
            phx-click="preset"
            phx-value-days="year"
            class="rounded-lg px-3 py-1 text-muted transition hover:text-strong"
          >
            Dieses Jahr
          </button>
        </div>
      </form>

      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <p class="text-xs text-base-content/60">Anfangsbestand</p>
          <p class="mt-1 font-mono text-xl font-semibold tabular-nums">
            {Format.amount(@report.total_opening, @currency)}
          </p>
          <p class="mt-1 text-xs text-base-content/50">
            vor {format_date(@report.from)}
          </p>
        </div>
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <p class="text-xs text-base-content/60">Einnahmen</p>
          <p class="mt-1 font-mono text-xl font-semibold tabular-nums text-[var(--positive)]">
            {Format.amount(@report.total_income, @currency)}
          </p>
        </div>
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <p class="text-xs text-base-content/60">Ausgaben</p>
          <p class="mt-1 font-mono text-xl font-semibold tabular-nums">
            {Format.amount(@report.total_expenses, @currency)}
          </p>
        </div>
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <p class="text-xs text-base-content/60">Endbestand</p>
          <p class="mt-1 font-mono text-xl font-semibold tabular-nums">
            {Format.amount(@report.total_closing, @currency)}
          </p>
          <p class={["mt-1 text-xs font-medium", change_class(@report.total_change)]}>
            {Format.signed_amount(@report.total_change, @currency)} · {format_pct(
              @report.total_change_pct
            )}
          </p>
        </div>
      </div>

      <section class="surface-panel p-6">
        <h2 class="text-[15px] font-semibold tracking-tight text-strong">Saldenkurve</h2>

        <p :if={@chart.lines == []} class="py-12 text-center text-[13px] text-muted">
          Keine Konten oder Buchungen im gewählten Zeitraum.
        </p>

        <div :if={@chart.lines != []} class="mt-4 flex gap-3">
          <div class="relative w-24 shrink-0 text-right text-[11px] tabular-nums text-muted">
            <span
              :for={tick <- @chart.ticks}
              class="absolute right-0 -translate-y-1/2 whitespace-nowrap"
              style={"top: #{tick.y / @chart.height * 100}%"}
            >
              {Format.amount(tick.label, @currency)}
            </span>
          </div>
          <div class="min-w-0 flex-1">
            <svg
              id="balance-chart"
              viewBox={"0 0 #{@chart.width} #{@chart.height}"}
              preserveAspectRatio="none"
              class="h-60 w-full overflow-visible"
              role="img"
              aria-label="Saldenkurve je Konto"
            >
              <line
                :for={tick <- @chart.ticks}
                x1="0"
                x2={@chart.width}
                y1={tick.y}
                y2={tick.y}
                stroke="var(--border-faint)"
                vector-effect="non-scaling-stroke"
              />
              <path
                :for={line <- @chart.lines}
                data-account={line.name}
                d={line.path}
                fill="none"
                stroke={line.color}
                stroke-width="2"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <div class="mt-2 flex justify-between text-[11px] text-muted">
              <span>{format_date(@chart.from)}</span>
              <span>{format_date(@chart.to)}</span>
            </div>
          </div>
        </div>

        <div :if={@chart.lines != []} class="mt-4 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted">
          <span :for={line <- @chart.lines} class="inline-flex items-center gap-1.5">
            <span class="size-2 rounded-full" style={"background: #{line.color}"} />
            {line.name}
          </span>
        </div>
      </section>

      <div class="overflow-hidden rounded-lg border border-base-300 bg-base-100">
        <table id="balance-table" class="responsive-table w-full text-sm">
          <thead class="bg-base-200 text-base-content/70">
            <tr>
              <th class="px-4 py-2 text-left font-medium">Konto</th>
              <th class="px-4 py-2 text-right font-medium">Anfangsbestand</th>
              <th class="px-4 py-2 text-right font-medium">Einnahmen</th>
              <th class="px-4 py-2 text-right font-medium">Ausgaben</th>
              <th class="px-4 py-2 text-right font-medium">Endbestand</th>
              <th class="px-4 py-2 text-right font-medium">Veränderung</th>
            </tr>
          </thead>
          <tbody>
            <tr :if={@report.rows == []}>
              <td colspan="6" class="px-4 py-8 text-center text-base-content/60">
                Noch keine Konten angelegt.
              </td>
            </tr>
            <tr
              :for={row <- @report.rows}
              id={"balance-row-#{row.account.id}"}
              class="border-t border-base-300"
            >
              <td class="responsive-table-title px-4 py-2">
                <div class="font-medium">{row.account.name}</div>
                <div class="text-xs text-base-content/50">
                  {row.account.bank || "—"}
                </div>
              </td>
              <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Anfangsbestand">
                {Format.amount(row.opening, @currency)}
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums text-[var(--positive)]"
                data-label="Einnahmen"
              >
                {Format.amount(row.income, @currency)}
              </td>
              <td class="px-4 py-2 text-right font-mono tabular-nums" data-label="Ausgaben">
                {Format.amount(row.expenses, @currency)}
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums font-medium"
                data-label="Endbestand"
              >
                {Format.amount(row.closing, @currency)}
              </td>
              <td
                class={[
                  "px-4 py-2 text-right font-mono tabular-nums",
                  change_class(row.change)
                ]}
                data-label="Veränderung"
              >
                {Format.signed_amount(row.change, @currency)}
                <span class="block text-xs text-base-content/50">
                  {format_pct(row.change_pct)}
                </span>
              </td>
            </tr>
          </tbody>
          <tfoot :if={@report.rows != []} class="border-t-2 border-base-300 bg-base-200/50">
            <tr id="balance-total-row">
              <td colspan="1" class="responsive-table-title px-4 py-2 text-right font-medium">
                Summe
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums font-semibold"
                data-label="Anfangsbestand"
              >
                {Format.amount(@report.total_opening, @currency)}
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums font-semibold text-[var(--positive)]"
                data-label="Einnahmen"
              >
                {Format.amount(@report.total_income, @currency)}
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums font-semibold"
                data-label="Ausgaben"
              >
                {Format.amount(@report.total_expenses, @currency)}
              </td>
              <td
                class="px-4 py-2 text-right font-mono tabular-nums font-semibold"
                data-label="Endbestand"
              >
                {Format.amount(@report.total_closing, @currency)}
              </td>
              <td
                class={[
                  "px-4 py-2 text-right font-mono tabular-nums font-semibold",
                  change_class(@report.total_change)
                ]}
                data-label="Veränderung"
              >
                {Format.signed_amount(@report.total_change, @currency)}
                <span class="block text-xs text-base-content/50">
                  {format_pct(@report.total_change_pct)}
                </span>
              </td>
            </tr>
          </tfoot>
        </table>
      </div>

      <%!-- Calibration: manual support points that override the computed
            balance at the end of their day. --%>
      <section
        id="calibrations"
        class="surface-panel p-6 print:hidden"
      >
        <h2 class="text-sm font-medium">Kalibrierung</h2>
        <p class="mt-1 text-xs text-base-content/60">
          Stützpunkte setzen den Saldo eines Kontos am Ende eines Tages fest. Die Saldenkurve
          springt dort auf den eingetragenen Wert und rechnet ab dann mit den Umsätzen weiter.
        </p>

        <.form
          :if={@report.rows != []}
          for={@calibration_form}
          id="calibration-form"
          phx-submit="save_calibration"
          class="mt-4 grid gap-3 sm:grid-cols-[2fr_1fr_1fr_auto] sm:items-end"
        >
          <.input
            field={@calibration_form[:account_id]}
            type="select"
            label="Konto"
            options={Enum.map(@report.rows, &{&1.account.name, &1.account.id})}
          />
          <.input field={@calibration_form[:date]} type="date" label="Datum" />
          <.input
            field={@calibration_form[:balance]}
            type="text"
            inputmode="decimal"
            label={"Saldo (#{Finance.Money.symbol(@currency)})"}
            placeholder="z. B. 1.234,56"
          />
          <button
            type="submit"
            id="save-calibration"
            class="mb-2 rounded-md bg-primary px-3 py-2 text-sm font-medium text-primary-content transition hover:opacity-90 active:scale-[0.98]"
          >
            Stützpunkt setzen
          </button>
        </.form>

        <ul id="calibration-list" class="mt-4 divide-y divide-base-300 text-sm">
          <li :if={@calibrations == []} class="py-2 text-base-content/50">
            Noch keine Stützpunkte.
          </li>
          <li
            :for={c <- @calibrations}
            id={"calibration-#{c.id}"}
            class="flex items-center justify-between gap-3 py-2"
          >
            <span>
              <span class="font-medium">{c.account.name}</span>
              <span class="text-base-content/60">· {format_date(c.date)}</span>
            </span>
            <span class="flex items-center gap-3">
              <span class="font-mono tabular-nums">
                {Format.amount(c.balance, c.account.currency)}
              </span>
              <button
                type="button"
                id={"delete-calibration-#{c.id}"}
                phx-click="delete_calibration"
                phx-value-id={c.id}
                data-confirm="Stützpunkt löschen?"
                class="rounded p-1 text-base-content/50 transition hover:bg-error/10 hover:text-error"
                aria-label="Stützpunkt löschen"
              >
                <.icon name="hero-trash-mini" class="size-4" />
              </button>
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")
end
