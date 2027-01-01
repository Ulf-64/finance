defmodule FinanceWeb.TaxLive do
  @moduledoc """
  Yearly capital gains tax overview of the depots: realized gains,
  dividends, fund distributions and interest per loss pot, Sparer-Pauschbetrag,
  estimated tax, and the sales and incomes of the year.

  Everything comes from `Finance.Tax.year_report/2`, plus the deductible
  expenses of `Finance.Tax.Deductions.year/2`. Estimate, not tax advice.
  """

  use FinanceWeb, :live_view

  alias Finance.Depots
  alias Finance.Tax
  alias Finance.Tax.Deductions

  @impl true
  def mount(_params, _session, socket) do
    holdings =
      socket.assigns.current_scope
      |> Depots.list_depots()
      |> Enum.flat_map(fn depot -> Enum.map(depot.holdings, &{depot, &1}) end)
      |> Enum.filter(fn {_depot, holding} -> holding.isin end)

    {:ok,
     socket
     |> assign(:sim_holdings, holdings)
     |> assign(:sim_form, to_form(%{}, as: :sim))
     |> assign(:sim_result, nil)
     |> assign(:sim_error, nil)}
  end

  @impl true
  def handle_event("simulate", %{"sim" => params}, socket) do
    scope = socket.assigns.current_scope
    holding = Depots.get_holding!(scope, params["holding_id"])

    result =
      Tax.simulate_sale(
        scope,
        holding,
        parse_decimal(params["quantity"]),
        parse_decimal(params["price"]),
        parse_decimal(params["fees"])
      )

    socket = assign(socket, :sim_form, to_form(params, as: :sim))

    case result do
      {:ok, simulation} ->
        {:noreply,
         assign(socket, sim_result: Map.put(simulation, :holding, holding), sim_error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, sim_result: nil, sim_error: sim_error(reason))}
    end
  end

  defp parse_decimal(value) when is_binary(value) do
    case value |> String.trim() |> String.replace(",", ".") |> Decimal.parse() do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp parse_decimal(_), do: nil

  defp sim_error(:invalid_quantity), do: "Bitte eine Stückzahl größer als 0 eingeben."
  defp sim_error(:quantity_exceeds_position), do: "Mehr Stücke als im Bestand."
  defp sim_error(:no_price), do: "Für diese Position gibt es keinen Kurs; bitte einen eingeben."
  defp sim_error(:invalid_fees), do: "Gebühren können nicht negativ sein."
  defp sim_error(:no_isin), do: "Diese Position hat keine ISIN."

  defp holding_options(holdings) do
    Enum.map(holdings, fn {depot, holding} ->
      {"#{holding.name} · #{depot.name} (#{quantity(holding.quantity)} Stück)", holding.id}
    end)
  end

  @impl true
  def handle_params(params, _uri, socket) do
    year = parse_year(params["jahr"])
    report = Tax.year_report(socket.assigns.current_scope, year)

    {:noreply,
     socket
     |> assign(:page_title, "Steuern #{year}")
     |> assign(:report, report)
     |> assign(:allowance, Tax.allowance_status(socket.assigns.current_scope, year))
     |> assign(:estimate, report.estimate)
     |> assign(:deductions, Deductions.year(socket.assigns.current_scope, year))
     |> assign(:years, Enum.uniq(Enum.sort([year, today_year() | report.years], :desc)))
     |> assign(:sales_empty?, report.sales == [])
     |> assign(:incomes_empty?, report.incomes == [])
     |> stream(:sales, report.sales, reset: true, dom_id: &"sale-#{&1.trade.id}")
     |> stream(:incomes, report.incomes, reset: true, dom_id: &"income-#{&1.id}")}
  end

  defp parse_year(value) when is_binary(value) do
    case Integer.parse(value) do
      {year, ""} when year in 2000..2100 -> year
      _ -> today_year()
    end
  end

  defp parse_year(_), do: today_year()

  defp today_year, do: Date.utc_today().year

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Steuern {@report.year}
        <:subtitle>
          Geschätzte Abgeltungsteuer auf realisierte Gewinne, Dividenden und Zinsen deiner
          Depots und Konten
        </:subtitle>
        <:actions>
          <.link
            href={~p"/depots/steuern/export/xlsx?#{%{jahr: @report.year}}"}
            id="tax-export-xlsx"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
          >
            <.icon name="hero-arrow-down-tray-mini" class="size-4 align-text-bottom" /> XLSX
          </.link>
          <.link
            href={~p"/depots/steuern/export/csv?#{%{jahr: @report.year}}"}
            id="tax-export-csv"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
          >
            CSV
          </.link>
          <.link
            navigate={~p"/einstellungen/steuern"}
            id="tax-settings-link"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
          >
            <.icon name="hero-adjustments-horizontal-mini" class="size-4 align-text-bottom" />
            Einstellungen
          </.link>
        </:actions>
      </.header>

      <nav id="tax-years" class="mb-6 flex gap-1 overflow-x-auto border-b border-base-300">
        <.link
          :for={year <- @years}
          id={"tax-year-#{year}"}
          patch={~p"/depots/steuern?jahr=#{year}"}
          class={[
            "-mb-px whitespace-nowrap border-b-2 px-3 py-2 text-sm tabular-nums transition-colors",
            if(year == @report.year,
              do: "border-primary font-medium text-base-content",
              else: "border-transparent text-base-content/60 hover:text-base-content"
            )
          ]}
        >
          {year}
        </.link>
      </nav>

      <div
        :if={@estimate.unknown_sales > 0}
        id="tax-unknown-warning"
        class="mb-4 rounded-md bg-warning/15 px-3 py-2 text-sm"
      >
        {@estimate.unknown_sales} Verkäufe ohne bekannten Einstand oder Wechselkurs sind nicht enthalten.
      </div>
      <div
        :if={@report.missing_fund_prices != []}
        id="tax-vp-missing-warning"
        class="mb-4 rounded-md bg-warning/15 px-3 py-2 text-sm"
      >
        Für {length(@report.missing_fund_prices)} Fonds fehlt ein Kurs zum Jahresende; ihre
        Vorabpauschale für {@report.year - 1} ist nicht enthalten. Kurse in den
        <.link navigate={~p"/einstellungen/steuern"} class="underline">Steuereinstellungen</.link>
        eintragen.
      </div>
      <div
        :if={@estimate.estimated?}
        id="tax-estimated-note"
        class="mb-4 rounded-md bg-base-200 px-3 py-2 text-sm text-base-content/70"
      >
        Einige Verkäufe nutzen Stücke aus der Zeit vor der Broker-Historie. Ihr Einstand ist
        aus dem heutigen Einstandskurs geschätzt.
      </div>

      <section id="tax-summary" class="grid gap-3 sm:grid-cols-3">
        <.stat id="tax-income" label="Kapitalerträge nach Verrechnung">
          {Format.amount(@estimate.income)}
        </.stat>
        <.stat id="tax-allowance" label="Sparer-Pauschbetrag genutzt">
          {Format.amount(@estimate.allowance_used)}
          <span class="text-sm font-normal text-base-content/60">
            von {Format.amount(@estimate.allowance)}
          </span>
        </.stat>
        <.stat id="tax-total" label="Geschätzte Steuer">
          {Format.amount(@estimate.tax.total)}
        </.stat>
      </section>

      <section
        :if={@allowance.depots != []}
        id="tax-depots"
        class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-1 text-sm font-medium">Freistellungsaufträge je Depot</h2>
        <p class="mb-3 text-xs text-base-content/60">
          Jede Bank verrechnet nur ihre eigenen Verkäufe, Dividenden und Zinsen. Liegen sie über
          dem Freistellungsauftrag, behält die Bank Steuer ein.
        </p>
        <ul class="space-y-3">
          <li :for={row <- @allowance.depots} id={"tax-depot-#{row.depot.id}"} class="text-sm">
            <div class="flex justify-between gap-4">
              <span class="font-medium">{row.depot.name}</span>
              <span class="tabular-nums">
                {Format.amount(row.income)}
                <span class="text-base-content/60">
                  von {Format.amount(row.exemption_order || Decimal.new(0))}
                </span>
              </span>
            </div>
            <.progress value={row.income} max={row.exemption_order} over={row.over?} />
            <p :if={row.over?} class="mt-1 text-xs text-warning">
              Über dem Freistellungsauftrag: die Bank behält Steuer ein.
            </p>
          </li>
        </ul>
        <.link navigate={~p"/einstellungen/steuern"} class="link mt-3 inline-block text-xs">
          Freistellungsaufträge ändern
        </.link>
      </section>

      <section class="mt-6 grid gap-3 md:grid-cols-2">
        <div id="tax-pot-share" class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-2 text-sm font-medium">Aktien</h2>
          <dl class="space-y-1 text-sm">
            <.row label="Gewinne">{Format.amount(@estimate.share.gains)}</.row>
            <.row label="Verluste">{Format.amount(Decimal.negate(@estimate.share.losses))}</.row>
            <.row label="Saldo inkl. Vortrag" strong>
              {Format.signed_amount(@estimate.share.net)}
            </.row>
          </dl>
          <p class="mt-2 text-xs text-base-content/60">
            Aktienverluste werden nur mit Aktiengewinnen verrechnet.
          </p>
        </div>

        <div id="tax-pot-other" class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-2 text-sm font-medium">Fonds und Sonstiges</h2>
          <dl class="space-y-1 text-sm">
            <.row label="Gewinne">{Format.amount(@estimate.other.gains)}</.row>
            <.row label="Verluste">{Format.amount(Decimal.negate(@estimate.other.losses))}</.row>
            <.row label="Zinsen, Dividenden und Ausschüttungen">
              {Format.amount(@estimate.other.income)}
            </.row>
            <.row label="Teilfreistellung (nicht steuerpflichtig)">
              {Format.signed_amount(@estimate.other.exempt)}
            </.row>
            <.row label="Saldo inkl. Vortrag" strong>
              {Format.signed_amount(@estimate.other.net)}
            </.row>
          </dl>
          <p class="mt-2 text-xs text-base-content/60">
            Gewinne und Verluste nach Teilfreistellung; Verluste hier mindern auch Aktiengewinne.
          </p>
        </div>
      </section>

      <section class="mt-6 grid gap-3 md:grid-cols-2">
        <div id="tax-breakdown" class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-2 text-sm font-medium">Steuer</h2>
          <dl class="space-y-1 text-sm">
            <.row label="Steuerpflichtig nach Pauschbetrag">{Format.amount(@estimate.taxable)}</.row>
            <.row label="Abgeltungsteuer">{Format.amount(@estimate.tax.income_tax)}</.row>
            <.row label="Solidaritätszuschlag">{Format.amount(@estimate.tax.soli)}</.row>
            <.row label="Kirchensteuer">{Format.amount(@estimate.tax.church)}</.row>
            <.row label="Summe" strong>{Format.amount(@estimate.tax.total)}</.row>
            <.row label="Auf Zinsen und Dividenden schon einbehalten">
              {Format.amount(@estimate.withheld)}
            </.row>
          </dl>
        </div>

        <div id="tax-carry-forward" class="rounded-lg border border-base-300 bg-base-100 p-4">
          <h2 class="mb-2 text-sm font-medium">Verlustvortrag ins Folgejahr</h2>
          <dl class="space-y-1 text-sm">
            <.row label="Aktien">{Format.amount(@estimate.carry_forward.share)}</.row>
            <.row label="Fonds und Sonstiges">{Format.amount(@estimate.carry_forward.other)}</.row>
          </dl>
          <p class="mt-2 text-xs text-base-content/60">
            Deutsche Banken und Broker behalten die Steuer meist selbst ein. Die Anlage KAP
            brauchst du, wenn das nicht passiert ist (z. B. ausländischer Broker) oder um
            Verluste und Pauschbetrag über mehrere Banken zu verrechnen. Frist für {@report.year} ohne Steuerberatung: 31. Juli {@report.year +
              1}.
          </p>
        </div>
      </section>

      <section id="tax-simulation" class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4">
        <h2 class="mb-1 text-sm font-medium">Verkauf simulieren</h2>
        <p class="mb-3 text-xs text-base-content/60">
          Was ein Verkauf heute nach FIFO an Steuer kosten würde, mit den Verkäufen dieses Jahres.
          Ohne Angabe gelten die Gebühren des letzten Verkaufs in diesem Depot.
        </p>

        <p :if={@sim_holdings == []} class="text-sm text-base-content/60">
          Keine Positionen mit ISIN im Bestand.
        </p>

        <.form
          :if={@sim_holdings != []}
          for={@sim_form}
          id="sale-sim-form"
          phx-submit="simulate"
          class="grid gap-x-3 sm:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,1fr)_minmax(0,1fr)_auto] sm:items-end"
        >
          <.input
            field={@sim_form[:holding_id]}
            type="select"
            label="Position"
            options={holding_options(@sim_holdings)}
          />
          <.input field={@sim_form[:quantity]} type="text" label="Stück" inputmode="decimal" />
          <.input
            field={@sim_form[:price]}
            type="text"
            label="Kurs (optional)"
            inputmode="decimal"
            placeholder="aktueller Kurs"
          />
          <.input
            field={@sim_form[:fees]}
            type="text"
            label="Gebühren (optional)"
            inputmode="decimal"
            placeholder="wie zuletzt"
          />
          <div class="mb-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
            >
              Berechnen
            </button>
          </div>
        </.form>

        <p :if={@sim_error} id="sale-sim-error" class="mt-2 text-sm text-error">{@sim_error}</p>

        <div :if={@sim_result} id="sale-sim-result" class="mt-4 space-y-3">
          <div class="grid gap-3 sm:grid-cols-3">
            <.stat id="sale-sim-gain" label="Gewinn nach FIFO">
              {Format.signed_amount(@sim_result.sale.gain_eur)}
            </.stat>
            <.stat id="sale-sim-tax" label="Zusätzliche Steuer">
              {Format.amount(@sim_result.extra_tax)}
            </.stat>
            <.stat id="sale-sim-net" label="Erlös nach Steuer">
              {maybe_amount(
                @sim_result.sale.proceeds_eur &&
                  Decimal.sub(@sim_result.sale.proceeds_eur, @sim_result.extra_tax)
              )}
            </.stat>
          </div>

          <p id="sale-sim-fees" class="text-xs text-base-content/60">
            Gebühren: {Format.amount(@sim_result.fees, @sim_result.holding.currency)}
            {fees_source_label(@sim_result.fees_source)}
          </p>

          <p :if={@sim_result.sale.status != :exact} class="text-xs text-warning">
            {status_label(@sim_result.sale.status)}: Teile des Einstands stammen aus der Zeit vor
            der Broker-Historie oder es fehlt ein Wechselkurs.
          </p>

          <table class="w-full text-sm">
            <thead class="text-left text-xs text-base-content/60">
              <tr>
                <th class="py-1 font-normal">Los</th>
                <th class="py-1 text-right font-normal">Stück</th>
                <th class="py-1 text-right font-normal">Einstand</th>
              </tr>
            </thead>
            <tbody id="sale-sim-lots">
              <tr :for={lot <- @sim_result.sale.lots} class="border-t border-base-300">
                <td class="py-1">{lot_label(lot)}</td>
                <td class="py-1 text-right tabular-nums">{quantity(lot.quantity)}</td>
                <td class="py-1 text-right tabular-nums">{maybe_amount(lot.cost_eur)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <section class="mt-6 rounded-lg border border-base-300 bg-base-100">
        <h2 class="border-b border-base-300 px-4 py-3 text-sm font-medium">
          Verkäufe {@report.year}
        </h2>

        <p :if={@sales_empty?} id="tax-sales-empty" class="px-4 py-6 text-sm text-base-content/60">
          In diesem Jahr gab es keine Verkäufe.
        </p>

        <div :if={!@sales_empty?} class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left text-xs text-base-content/60">
              <tr>
                <th class="px-4 py-2 font-normal">Datum</th>
                <th class="px-4 py-2 font-normal">Wertpapier</th>
                <th class="px-4 py-2 text-right font-normal">Stück</th>
                <th class="px-4 py-2 text-right font-normal">Erlös</th>
                <th class="px-4 py-2 text-right font-normal">Einstand</th>
                <th class="px-4 py-2 text-right font-normal">Gewinn</th>
              </tr>
            </thead>
            <tbody id="tax-sales" phx-update="stream">
              <tr
                :for={{id, sale} <- @streams.sales}
                id={id}
                class="border-t border-base-300 transition-colors hover:bg-base-200/50"
              >
                <td class="px-4 py-2 tabular-nums">
                  {Calendar.strftime(sale.trade.executed_at, "%d.%m.%Y")}
                </td>
                <td class="px-4 py-2">
                  <div>{sale.trade.name}</div>
                  <div class="text-xs text-base-content/60">{sale.trade.isin}</div>
                </td>
                <td class="px-4 py-2 text-right tabular-nums">{quantity(sale.trade.quantity)}</td>
                <td class="px-4 py-2 text-right tabular-nums">{maybe_amount(sale.proceeds_eur)}</td>
                <td class="px-4 py-2 text-right tabular-nums">{maybe_amount(sale.cost_eur)}</td>
                <td class="px-4 py-2 text-right tabular-nums">
                  {Format.signed_amount(sale.gain_eur)}
                  <span
                    :if={sale.status != :exact}
                    class="ml-1 rounded bg-base-200 px-1.5 py-0.5 text-xs text-base-content/70"
                  >
                    {status_label(sale.status)}
                  </span>
                  <div
                    :if={Decimal.gt?(sale.vorabpauschale_eur, 0)}
                    class="text-xs text-base-content/60"
                  >
                    abzgl. Vorabpauschale {Format.amount(sale.vorabpauschale_eur)}
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <section class="mt-6 rounded-lg border border-base-300 bg-base-100">
        <h2 class="border-b border-base-300 px-4 py-3 text-sm font-medium">
          Zinsen, Dividenden, Ausschüttungen und Vorabpauschalen {@report.year}
        </h2>

        <p
          :if={@incomes_empty?}
          id="tax-incomes-empty"
          class="px-4 py-6 text-sm text-base-content/60"
        >
          In diesem Jahr gab es keine Zinsen, Dividenden oder Ausschüttungen.
        </p>

        <div :if={!@incomes_empty?} class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left text-xs text-base-content/60">
              <tr>
                <th class="px-4 py-2 font-normal">Datum</th>
                <th class="px-4 py-2 font-normal">Art</th>
                <th class="px-4 py-2 font-normal">Depot / Konto</th>
                <th class="px-4 py-2 text-right font-normal">Brutto</th>
                <th class="px-4 py-2 text-right font-normal">Einbehaltene Steuer</th>
              </tr>
            </thead>
            <tbody id="tax-incomes" phx-update="stream">
              <tr
                :for={{id, income} <- @streams.incomes}
                id={id}
                class="border-t border-base-300 transition-colors hover:bg-base-200/50"
              >
                <td class="px-4 py-2 tabular-nums">
                  {Calendar.strftime(income.received_on, "%d.%m.%Y")}
                </td>
                <td class="px-4 py-2">
                  <div>
                    {kind_label(income.kind)}
                    <span
                      :if={Map.get(income, :estimated?)}
                      class="ml-1 rounded bg-base-200 px-1.5 py-0.5 text-xs text-base-content/70"
                    >
                      geschätzt
                    </span>
                  </div>
                  <div :if={income.isin} class="text-xs text-base-content/60">{income.isin}</div>
                </td>
                <td class="px-4 py-2">{owner_name(income)}</td>
                <td class="px-4 py-2 text-right tabular-nums">{Format.amount(income.gross_eur)}</td>
                <td class="px-4 py-2 text-right tabular-nums">
                  {maybe_amount(income.tax_withheld_eur)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <section
        id="tax-deductions"
        class="mt-6 overflow-hidden rounded-lg border border-base-300 bg-base-100"
      >
        <h2 class="border-b border-base-300 px-4 py-3 text-sm font-medium">
          Absetzbare Ausgaben {@report.year}
        </h2>

        <p
          :if={@deductions.items == []}
          id="tax-deductions-empty"
          class="px-4 py-6 text-sm text-base-content/60"
        >
          Noch keine Kategorie einem Steuerposten zugeordnet.
          <.link navigate={~p"/einstellungen/steuern"} class="text-primary hover:underline">
            Zuordnen
          </.link>
        </p>

        <details
          :for={item <- @deductions.items}
          id={"tax-item-#{item.key}"}
          class="border-t border-base-300 first-of-type:border-t-0"
        >
          <summary class="flex cursor-pointer items-center justify-between gap-3 px-4 py-3 text-sm hover:bg-base-200/50">
            <span>
              {item.label}
              <span class="text-xs text-base-content/60">
                · {item.reference} · {Enum.join(item.categories, ", ")} · {length(item.bookings)} Buchungen
              </span>
            </span>
            <span class="font-medium tabular-nums">{Format.amount(item.total)}</span>
          </summary>
          <table :if={item.bookings != []} class="w-full text-sm">
            <tbody>
              <tr
                :for={b <- item.bookings}
                id={"tax-booking-#{b.id}"}
                class="border-t border-base-300"
              >
                <td class="px-4 py-2 tabular-nums">
                  {Calendar.strftime(b.booking_date, "%d.%m.%Y")}
                </td>
                <td class="px-4 py-2">
                  <div>{b.payee || b.payer}</div>
                  <div class="text-xs text-base-content/60">{b.category} · {b.purpose}</div>
                </td>
                <td class="px-4 py-2 text-right tabular-nums">
                  {Format.amount(Decimal.negate(b.amount))}
                </td>
              </tr>
            </tbody>
          </table>
        </details>

        <p
          :if={@deductions.items != []}
          class="border-t border-base-300 px-4 py-3 text-xs text-base-content/60"
        >
          Summen der zugeordneten Kategorien, Erstattungen abgezogen. Prüfe sie selbst: Höchstbeträge,
          der Lohnanteil bei Handwerkerrechnungen und Belege gehören nicht dazu.
        </p>
      </section>

      <p class="mt-6 text-xs text-base-content/50">
        Schätzung, keine Steuerberatung. Enthalten sind Verkäufe, Dividenden, Ausschüttungen und
        Zinsen aus den verbundenen Depots und Konten.
      </p>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="rounded-lg border border-base-300 bg-base-100 p-4">
      <div class="text-xs text-base-content/60">{@label}</div>
      <div class="mt-1 text-xl font-semibold tabular-nums">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :strong, :boolean, default: false
  slot :inner_block, required: true

  defp row(assigns) do
    ~H"""
    <div class={["flex justify-between gap-4", @strong && "border-t border-base-300 pt-1 font-medium"]}>
      <dt class="text-base-content/70">{@label}</dt>
      <dd class="tabular-nums">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :value, Decimal, required: true
  attr :max, Decimal, default: nil
  attr :over, :boolean, default: false

  defp progress(assigns) do
    ~H"""
    <div class="mt-1 h-1.5 overflow-hidden rounded-full bg-base-200">
      <div
        class={[
          "h-full rounded-full transition-[width] duration-500",
          if(@over, do: "bg-warning", else: "bg-primary")
        ]}
        style={"width: #{percent(@value, @max)}%"}
      />
    </div>
    """
  end

  defp percent(_value, nil), do: 100

  defp percent(value, max) do
    if Decimal.gt?(max, 0),
      do: value |> Decimal.div(max) |> Decimal.mult(100) |> Decimal.min(100) |> Decimal.round(1),
      else: 100
  end

  defp maybe_amount(nil), do: "—"
  defp maybe_amount(amount), do: Format.amount(amount)

  defp quantity(q), do: q |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp lot_label(%{trade: :opening}), do: "vor der Broker-Historie"

  defp lot_label(%{trade: trade}),
    do: "Kauf vom #{Calendar.strftime(trade.executed_at, "%d.%m.%Y")}"

  defp kind_label("interest"), do: "Zinsen"
  defp kind_label("dividend"), do: "Dividende"
  defp kind_label("distribution"), do: "Ausschüttung"
  defp kind_label("vorabpauschale"), do: "Vorabpauschale"

  defp owner_name(%{depot: %{name: name}}), do: name
  defp owner_name(%{account: %{name: name}}), do: name
  defp owner_name(_income), do: "—"

  defp fees_source_label(:entered), do: "(eingegeben)"
  defp fees_source_label(:last_sale), do: "(wie beim letzten Verkauf in diesem Depot)"
  defp fees_source_label(:none), do: "(kein früherer Verkauf in diesem Depot)"

  defp status_label(:estimated), do: "geschätzt"
  defp status_label(:unknown), do: "unbekannt"
end
