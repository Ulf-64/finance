defmodule FinanceWeb.LiquidityLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Liquidity
  alias Finance.Liquidity.Scenario
  alias Finance.Notifications
  alias Finance.Transactions

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:horizon_days, Liquidity.default_horizon_days())
     |> assign(:horizon_options, Liquidity.horizon_options())
     |> assign(:currency, Accounts.default_currency(socket.assigns.current_scope))
     |> assign(:currency_options, Transactions.list_currencies(socket.assigns.current_scope))
     |> assign(:scenario_form, scenario_form(empty_scenario_params()))
     |> load_forecast()}
  end

  @impl true
  def handle_event("horizon", params, socket) do
    socket =
      socket
      |> assign(
        :horizon_days,
        parse_horizon(Map.get(params, "horizon"), socket.assigns.horizon_days)
      )
      |> assign(:currency, Map.get(params, "currency", socket.assigns.currency))
      |> load_forecast()

    {:noreply, socket}
  end

  @impl true
  def handle_event("simulate", %{"scenario" => params}, socket) do
    socket =
      socket
      |> assign(:scenario_form, scenario_form(take_scenario_params(params)))
      |> load_forecast()

    {:noreply, socket}
  end

  def handle_event("reset-scenario", _params, socket) do
    socket =
      socket
      |> assign(:scenario_form, scenario_form(empty_scenario_params()))
      |> load_forecast()

    {:noreply, socket}
  end

  defp empty_scenario_params do
    %{
      "one_off_amount" => "",
      "one_off_date" => Date.to_iso8601(Date.utc_today()),
      "monthly_amount" => ""
    }
  end

  defp take_scenario_params(params) do
    Map.take(params, ["one_off_amount", "one_off_date", "monthly_amount"])
  end

  defp scenario_form(params), do: to_form(params, as: :scenario)

  defp load_forecast(socket) do
    scope = socket.assigns.current_scope
    today = Date.utc_today()
    currency = socket.assigns.currency

    %{forecast: forecast, variable: variable, scenario: scenario} =
      Liquidity.overview(scope,
        horizon_days: socket.assigns.horizon_days,
        currency: currency,
        today: today,
        adjustments: Scenario.parse(socket.assigns.scenario_form.params)
      )

    # The same reserve the push alert uses, so the page and the message can't
    # disagree about whether things look tight.
    threshold = Notifications.get_settings(scope).liquidity_threshold

    socket
    |> assign(:forecast, forecast)
    |> assign(:variable, variable)
    |> assign(:threshold, threshold)
    |> assign(:below_threshold?, Liquidity.tight?(forecast, threshold))
    |> assign(:scenario, scenario)
    |> assign(:chart, chart(forecast, scenario, threshold))
  end

  defp parse_horizon(value, fallback) do
    case Integer.parse(value) do
      {days, ""} -> if days in Liquidity.horizon_options(), do: days, else: fallback
      _ -> fallback
    end
  end

  @chart_width 800
  @chart_height 240

  # The projected balance as area and line, the what-if run dashed on top and
  # the reserve as a horizontal rule — all on one shared scale, so the
  # reserve line always stays in view.
  defp chart(forecast, scenario, threshold) do
    baseline = Enum.map(forecast.daily, &Decimal.to_float(&1.balance))

    alternative =
      if scenario, do: Enum.map(scenario.scenario.daily, &Decimal.to_float(&1.balance))

    reserve = Decimal.to_float(threshold)

    {min, max} = Enum.min_max([reserve | baseline ++ (alternative || [])])
    {min, max} = if min == max, do: {min - 1, max + 1}, else: {min, max}
    steps = max(length(baseline) - 1, 1)

    x = fn index -> round1(index / steps * @chart_width) end
    y = fn value -> round1(8 + (@chart_height - 16) * (1 - (value - min) / (max - min))) end

    line = fn values ->
      values
      |> Enum.with_index()
      |> Enum.map_join(" ", fn
        {value, 0} -> "M0,#{y.(value)}"
        {value, index} -> "L#{x.(index)},#{y.(value)}"
      end)
    end

    baseline_path = line.(baseline)
    low_index = Enum.find_index(forecast.daily, &(&1.date == forecast.low_point.date)) || 0

    %{
      width: @chart_width,
      height: @chart_height,
      line: baseline_path,
      area: "#{baseline_path} L#{@chart_width},#{@chart_height} L0,#{@chart_height} Z",
      scenario: alternative && line.(alternative),
      reserve_y: y.(reserve),
      low: {x.(low_index), y.(Decimal.to_float(forecast.low_point.balance))},
      ticks:
        for(value <- [max, (min + max) / 2, min], do: %{y: y.(value), label: round_euro(value)}),
      start_date: forecast.start_date,
      end_date: forecast.end_date
    }
  end

  defp round1(number), do: Float.round(number * 1.0, 1)

  defp round_euro(value), do: value |> Decimal.from_float() |> Decimal.round(0)

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp balance_class(%Decimal{} = balance) do
    cond do
      Decimal.negative?(balance) -> "text-[var(--negative)]"
      Decimal.equal?(balance, 0) -> "text-muted"
      true -> "text-strong"
    end
  end

  # Only the recurring weekly rate: the "Rest der Woche" row is a share of it.
  defp variable_breakdown?(%{source: :variable, cadence: :weekly}, %{categories: [_ | _]}),
    do: true

  defp variable_breakdown?(_event, _variable), do: false

  defp source_label(:contract), do: "Vertrag"
  defp source_label(:subscription), do: "Abo"
  defp source_label(:standing_order), do: "Dauerauftrag"
  defp source_label(:variable), do: "variabel"
  defp source_label(:scenario), do: "Szenario"

  defp cadence_label(:once), do: "einmalig"
  defp cadence_label(:weekly), do: "wöchentlich"
  defp cadence_label(:biweekly), do: "zweiwöchentlich"
  defp cadence_label(:monthly), do: "monatlich"
  defp cadence_label(:quarterly), do: "quartalsweise"
  defp cadence_label(:semi_annual), do: "halbjährlich"
  defp cadence_label(:annual), do: "jährlich"

  defp delta_class(%Decimal{} = delta) do
    cond do
      Decimal.negative?(delta) -> "text-[var(--negative)]"
      Decimal.equal?(delta, 0) -> "text-muted"
      true -> "text-[var(--positive)]"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Liquidität
        <:subtitle>
          Wie sich dein Kontostand entwickelt, wenn Verträge, Abos, Daueraufträge und deine üblichen Ausgaben weiterlaufen
        </:subtitle>
      </.header>

      <form id="horizon-filter" phx-change="horizon" class="flex items-center gap-2 text-[13px]">
        <span class="text-muted">Zeitraum</span>
        <select
          id="horizon-select"
          name="horizon"
          class="rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
        >
          <option :for={days <- @horizon_options} value={days} selected={days == @horizon_days}>
            {days} Tage
          </option>
        </select>

        <span :if={length(@currency_options) > 1} class="ml-2 text-base-content/70">Währung</span>
        <select
          :if={length(@currency_options) > 1}
          id="liquidity-currency"
          name="currency"
          class="rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
        >
          {Phoenix.HTML.Form.options_for_select(@currency_options, @currency)}
        </select>
      </form>

      <%!-- The verdict, before any chart: below the reserve or not. --%>
      <section
        :if={@below_threshold?}
        id="liquidity-warning"
        class="rounded-2xl bg-[var(--bg-elevated)] px-4 py-3 shadow-[var(--card-shadow)]"
      >
        <div class="flex items-start gap-3">
          <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-[var(--negative-soft)] text-[var(--negative)]">
            <.icon name="hero-exclamation-triangle" class="size-4" />
          </span>
          <div class="text-[13px]">
            <div class="font-medium text-strong">
              Am {format_date(@forecast.low_point.date)} nur noch {Format.amount(
                @forecast.low_point.balance
              )}
            </div>
            <div class="mt-0.5 text-muted">
              Das liegt unter deiner Reserve von {Format.amount(@threshold, @currency)}.
              <.link navigate={~p"/benachrichtigungen"} class="text-[var(--accent)] hover:underline">
                Reserve anpassen
              </.link>
            </div>
          </div>
        </div>
      </section>

      <section
        id="liquidity-summary"
        class="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4"
      >
        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="text-xs font-medium text-muted">Heute</div>
          <div class={[
            "mt-1 text-2xl font-semibold tabular-nums",
            balance_class(@forecast.opening_balance)
          ]}>
            {Format.amount(@forecast.opening_balance, @currency)}
          </div>
          <div class="mt-2 text-xs text-base-content/50">Summe aller Konten</div>
        </div>

        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="text-xs font-medium text-muted">Tiefpunkt</div>
          <div class={[
            "mt-1 text-2xl font-semibold tabular-nums",
            balance_class(@forecast.low_point.balance)
          ]}>
            {Format.amount(@forecast.low_point.balance, @currency)}
          </div>
          <div class="mt-2 text-xs text-base-content/50">
            am {format_date(@forecast.low_point.date)}
          </div>
        </div>

        <div class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="text-xs font-medium text-muted">
            In {@horizon_days} Tagen
          </div>
          <div class={[
            "mt-1 text-2xl font-semibold tabular-nums",
            balance_class(@forecast.closing_balance)
          ]}>
            {Format.amount(@forecast.closing_balance, @currency)}
          </div>
          <div class="mt-2 text-xs text-base-content/50">
            {Format.signed_amount(@forecast.total_income, @currency)} · {Format.amount(
              @forecast.total_expenses,
              @currency
            )}
          </div>
        </div>

        <div id="variable-spend" class="rounded-lg border border-base-300 bg-base-100 p-4">
          <div class="text-xs font-medium text-muted">
            Variable Ausgaben
          </div>
          <div class="mt-1 text-2xl font-semibold tabular-nums">
            {if @variable, do: Format.amount(@variable.monthly, @currency), else: "—"}
          </div>
          <div class="mt-2 text-xs text-base-content/50">
            {if @variable,
              do:
                "Ø pro Monat · Schwankung ±#{round(@variable.variance_pct)} % (seit #{@variable.months} Monaten)",
              else: "zu wenig Historie für eine Schätzung"}
          </div>
          <div id="variable-spend-hint" class="mt-1 text-xs text-base-content/50">
            Buchungen mit dem Tag „einmalig“ und in Umbuchungs-Kategorien zählen nicht mit.
          </div>
        </div>
      </section>

      <%!-- What-if: same projection, one hypothetical change on top. --%>
      <section class="surface-panel p-6">
        <div class="flex flex-wrap items-baseline justify-between gap-3">
          <h2 class="text-[15px] font-semibold tracking-tight text-strong">Kontostand-Prognose</h2>
          <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted">
            <span class="inline-flex items-center gap-1.5">
              <span class="h-0.5 w-4 rounded bg-[var(--accent)]" /> Prognose
            </span>
            <span :if={@chart.scenario} class="inline-flex items-center gap-1.5">
              <span class="h-0.5 w-4 rounded bg-[#bf5af2]" /> Szenario
            </span>
            <span class="inline-flex items-center gap-1.5">
              <span class="h-0.5 w-4 rounded bg-[var(--negative)]" /> Reserve
            </span>
          </div>
        </div>
        <div class="mt-4 flex gap-3">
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
              id="liquidity-chart"
              viewBox={"0 0 #{@chart.width} #{@chart.height}"}
              preserveAspectRatio="none"
              class="h-60 w-full overflow-visible"
              role="img"
              aria-label="Prognose des Kontostands"
            >
              <defs>
                <linearGradient id="liquidity-fill" x1="0" y1="0" x2="0" y2="1">
                  <stop offset="0" stop-color="var(--accent)" stop-opacity="0.16" />
                  <stop offset="1" stop-color="var(--accent)" stop-opacity="0" />
                </linearGradient>
              </defs>
              <line
                :for={tick <- @chart.ticks}
                x1="0"
                x2={@chart.width}
                y1={tick.y}
                y2={tick.y}
                stroke="var(--border-faint)"
                vector-effect="non-scaling-stroke"
              />
              <path d={@chart.area} fill="url(#liquidity-fill)" />
              <line
                id="liquidity-reserve"
                x1="0"
                x2={@chart.width}
                y1={@chart.reserve_y}
                y2={@chart.reserve_y}
                stroke="var(--negative)"
                stroke-width="1.5"
                stroke-dasharray="5 5"
                vector-effect="non-scaling-stroke"
              />
              <path
                d={@chart.line}
                fill="none"
                stroke="var(--accent)"
                stroke-width="2"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
              <path
                :if={@chart.scenario}
                id="liquidity-scenario"
                d={@chart.scenario}
                fill="none"
                stroke="#bf5af2"
                stroke-width="2"
                stroke-dasharray="6 4"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <div class="mt-2 flex justify-between text-[11px] text-muted">
              <span>{format_date(@chart.start_date)}</span>
              <span>
                Tiefpunkt {format_date(@forecast.low_point.date)} · {Format.amount(
                  @forecast.low_point.balance,
                  @currency
                )}
              </span>
              <span>{format_date(@chart.end_date)}</span>
            </div>
          </div>
        </div>
      </section>

      <%!-- What-if: same projection, one hypothetical change on top. --%>
      <section id="scenario" class="surface-panel p-6">
        <h2 class="text-[15px] font-semibold tracking-tight text-strong">Was wäre wenn?</h2>
        <p class="mt-1 mb-4 text-xs text-muted">
          Simuliere eine Sondertilgung, einen größeren Kauf, einen Gehaltswechsel oder eine andere
          Sparrate. Negative Beträge sind Ausgaben, positive Einnahmen.
        </p>

        <.form
          for={@scenario_form}
          id="scenario-form"
          phx-submit="simulate"
          class="grid grid-cols-1 gap-3 sm:grid-cols-4 sm:items-end"
        >
          <.input
            field={@scenario_form[:one_off_amount]}
            type="number"
            label="Einmalbetrag"
            step="0.01"
            inputmode="decimal"
            placeholder="z. B. -5000"
            class="mt-1 w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />

          <.input
            field={@scenario_form[:one_off_date]}
            type="date"
            label="am"
            class="mt-1 w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />

          <.input
            field={@scenario_form[:monthly_amount]}
            type="number"
            label="Monatliche Änderung"
            step="0.01"
            inputmode="decimal"
            placeholder="z. B. 200"
            class="mt-1 w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
          />

          <div class="mb-2 flex flex-wrap gap-2">
            <button
              id="scenario-submit"
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Simulieren
            </button>
            <button
              id="scenario-reset"
              type="button"
              phx-click="reset-scenario"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Zurücksetzen
            </button>
          </div>
        </.form>

        <div
          :if={@scenario}
          id="scenario-result"
          class="mt-4 grid grid-cols-1 gap-3 border-t border-base-300 pt-4 sm:grid-cols-3"
        >
          <div>
            <div class="text-xs font-medium text-muted">Tiefpunkt</div>
            <div class={[
              "mt-1 text-lg font-semibold tabular-nums",
              balance_class(@scenario.scenario.low_point.balance)
            ]}>
              {Format.amount(@scenario.scenario.low_point.balance, @currency)}
            </div>
            <div class="mt-1 text-xs text-base-content/50">
              statt {Format.amount(@scenario.baseline.low_point.balance, @currency)} am {format_date(
                @scenario.baseline.low_point.date
              )}
            </div>
          </div>

          <div>
            <div class="text-xs font-medium text-muted">
              In {@horizon_days} Tagen
            </div>
            <div class={[
              "mt-1 text-lg font-semibold tabular-nums",
              balance_class(@scenario.scenario.closing_balance)
            ]}>
              {Format.amount(@scenario.scenario.closing_balance, @currency)}
            </div>
            <div class="mt-1 text-xs text-base-content/50">
              statt {Format.amount(@scenario.baseline.closing_balance, @currency)}
            </div>
          </div>

          <div>
            <div class="text-xs font-medium text-muted">
              Vermögensaufbau
            </div>
            <div class={[
              "mt-1 text-lg font-semibold tabular-nums",
              delta_class(@scenario.closing_delta)
            ]}>
              {Format.signed_amount(@scenario.closing_delta, @currency)}
            </div>
            <div class="mt-1 text-xs text-base-content/50">
              Veränderung der liquiden Mittel im Zeitraum
            </div>
          </div>
        </div>

        <p
          :if={@scenario && @scenario.one_off_ignored?}
          id="scenario-one-off-ignored"
          class="mt-3 text-xs text-warning"
        >
          Der Einmalbetrag liegt außerhalb des Zeitraums ({format_date(@forecast.start_date)} bis {format_date(
            @forecast.end_date
          )}) und ist deshalb nicht berücksichtigt.
        </p>

        <p :if={@scenario} class="mt-3 text-xs text-base-content/50">
          Eine Sondertilgung senkt den Kontostand, aber auch die Restschuld — dein Nettovermögen
          bleibt gleich. Die Simulation zeigt den Effekt auf dein verfügbares Geld.
        </p>
      </section>

      <section id="liquidity-events">
        <h2 class="mb-2 px-1 text-[15px] font-semibold tracking-tight text-strong">
          Erwartete Buchungen
        </h2>

        <div
          :if={@forecast.events == []}
          class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-sm text-base-content/60"
        >
          Keine erwarteten Buchungen. Die Vorschau speist sich aus <.link
            navigate={~p"/contracts"}
            class="underline hover:text-base-content"
          >Verträgen</.link>,
          erkannten <.link navigate={~p"/subscriptions"} class="underline hover:text-base-content">Abos</.link>,
          <.link navigate={~p"/payments/standing-orders"} class="underline hover:text-base-content">
            Daueraufträgen
          </.link>
          und deinen variablen Ausgaben — sobald Daten vorliegen, erscheinen sie hier.
        </div>

        <div
          :if={@forecast.events != []}
          class="overflow-hidden rounded-lg border border-base-300 bg-base-100"
        >
          <table class="responsive-table w-full text-sm">
            <thead class="bg-base-200 text-base-content/70">
              <tr>
                <th class="px-4 py-2 text-left font-medium">Datum</th>
                <th class="px-4 py-2 text-left font-medium">Bezeichnung</th>
                <th class="px-4 py-2 text-right font-medium">Betrag</th>
                <th class="px-4 py-2 text-right font-medium">Saldo danach</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-base-300">
              <tr :for={event <- @forecast.events} class="hover:bg-base-200/40">
                <td class="whitespace-nowrap px-4 py-2 tabular-nums" data-label="Datum">
                  {format_date(event.date)}
                  <span :if={event.overdue} class="ml-1 text-xs text-warning">überfällig</span>
                </td>
                <td class="responsive-table-title px-4 py-2">
                  <span class="font-medium">{event.label}</span>
                  <span class="ml-2 text-xs text-base-content/50">
                    {source_label(event.source)} · {cadence_label(event.cadence)}
                  </span>
                  <details
                    :if={variable_breakdown?(event, @variable)}
                    id={"variable-categories-#{Date.to_iso8601(event.date)}"}
                    class="group mt-1 text-xs text-base-content/60"
                  >
                    <summary class="inline-flex cursor-pointer select-none items-center gap-1 hover:text-base-content">
                      <.icon
                        name="hero-chevron-right-mini"
                        class="size-3.5 transition-transform group-open:rotate-90"
                      /> Kategorien
                    </summary>
                    <ul class="mt-1 max-w-sm space-y-0.5 pl-5">
                      <li :for={category <- @variable.categories} class="flex justify-between gap-4">
                        <span class="truncate">{category.name || "Ohne Kategorie"}</span>
                        <span class="font-mono tabular-nums">
                          {Format.amount(category.weekly, @currency)}
                        </span>
                      </li>
                    </ul>
                  </details>
                </td>
                <td
                  class={[
                    "whitespace-nowrap px-4 py-2 text-right font-mono tabular-nums",
                    if(Decimal.negative?(event.amount),
                      do: "text-strong",
                      else: "text-[var(--positive)]"
                    )
                  ]}
                  data-label="Betrag"
                >
                  {Format.signed_amount(event.amount)}
                </td>
                <td
                  class={[
                    "whitespace-nowrap px-4 py-2 text-right font-mono tabular-nums",
                    balance_class(event.balance_after)
                  ]}
                  data-label="Saldo danach"
                >
                  {Format.amount(event.balance_after, @currency)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <p :if={Enum.any?(@forecast.events, & &1.overdue)} class="mt-2 text-xs text-base-content/50">
          „Überfällig" heißt: der Termin liegt hinter uns, die Buchung taucht in den importierten
          Daten aber noch nicht auf. Die Vorschau rechnet sie am ersten Tag ab.
        </p>
      </section>
    </Layouts.app>
    """
  end
end
