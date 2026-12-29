defmodule FinanceWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use FinanceWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :current_view, :atom,
    default: nil,
    doc:
      "the LiveView module rendering this layout; highlights its nav entry. " <>
        "Without it (log-in, registration) the page renders without navigation."

  attr :help_for, :atom,
    default: nil,
    doc:
      "the LiveView whose help the panel shows; defaults to `current_view`. " <>
        "Sub-pages that highlight their parent's nav entry pass `__MODULE__` here."

  attr :wide, :boolean,
    default: false,
    doc:
      "widen the content container from `max-w-2xl` (default, good for reading) " <>
        "to `max-w-7xl` (good for wide tables like /accounts, /transactions)"

  slot :inner_block, required: true

  def app(assigns) do
    assigns =
      assigns
      |> assign_new(:current_view, fn -> nil end)
      |> assign(:app_version, app_version())

    assigns =
      assign(assigns, :help, FinanceWeb.Help.page(assigns.help_for || assigns.current_view))

    ~H"""
    <div class="bg-page min-h-screen lg:flex">
      <aside
        :if={@current_view}
        class={[
          "surface-nav sticky top-0 hidden h-screen w-60 shrink-0 flex-col overflow-y-auto border-r px-3 py-5",
          "lg:flex print:hidden"
        ]}
      >
        <.brand app_version={@app_version} />
        <.sidebar_nav id="app-sidebar" current_view={@current_view} />
      </aside>

      <header
        :if={@current_view}
        class="surface-nav sticky top-0 z-40 border-b lg:hidden print:hidden"
      >
        <div class="flex h-14 items-center justify-between px-4">
          <.brand />
          <details class="relative" id="app-mobile-nav">
            <summary class={[
              "list-none grid h-10 w-10 place-items-center rounded-lg cursor-pointer text-strong",
              "hover:bg-[var(--nav-selected)] marker:hidden [&::-webkit-details-marker]:hidden"
            ]}>
              <.icon name="hero-bars-3" class="size-5" />
              <span class="sr-only">Menü</span>
            </summary>
            <div class={[
              "absolute right-0 mt-2 flex max-h-[80vh] w-64 flex-col overflow-y-auto rounded-2xl p-2",
              "surface-nav border shadow-xl shadow-black/10"
            ]}>
              <.sidebar_nav id="app-mobile-sidebar" current_view={@current_view} />
            </div>
          </details>
        </div>
      </header>

      <%!-- Log-in and registration: brand and the two entry points only. --%>
      <header :if={!@current_view} class="absolute inset-x-0 top-0 print:hidden">
        <div class="mx-auto flex h-16 max-w-6xl items-center justify-between px-6">
          <.link navigate={~p"/"} class="flex items-center gap-2.5">
            <img src={~p"/images/favicon.svg"} alt="" class="size-7 rounded-lg shadow-sm" />
            <span class="text-[15px] font-semibold tracking-tight text-strong">Finance</span>
          </.link>
          <%!-- Re-authentication shows this page to a signed-in user: no sign-up there. --%>
          <nav :if={!@current_scope} class="flex items-center gap-1 text-[13px] font-medium">
            <.link
              :if={!Finance.Demo.enabled?()}
              navigate={~p"/users/register"}
              class="rounded-full px-3.5 py-1.5 text-strong transition hover:bg-[var(--bg-soft)]"
            >
              Registrieren
            </.link>
            <.link
              navigate={~p"/users/log-in"}
              class="rounded-full bg-[var(--bg-soft)] px-3.5 py-1.5 text-strong transition hover:bg-[var(--border-strong)]"
            >
              Anmelden
            </.link>
          </nav>
        </div>
      </header>

      <main class={[
        "min-w-0 flex-1 px-4 py-8 sm:px-8 lg:px-12 lg:py-10 print:p-0",
        !@current_view && "pt-24 lg:pt-28"
      ]}>
        <div class={[
          "mx-auto space-y-4 print:max-w-none",
          if(@wide, do: "max-w-7xl", else: "max-w-2xl")
        ]}>
          <div
            :if={Finance.Demo.enabled?()}
            id="demo-banner"
            class="flex items-start gap-2.5 rounded-xl bg-[var(--accent-soft)] px-4 py-2.5 text-[13px] text-strong print:hidden"
          >
            <.icon name="hero-beaker-mini" class="mt-0.5 size-4 shrink-0 text-[var(--accent)]" />
            <p>
              <span class="font-semibold">Demo mit Beispieldaten.</span>
              Alles wird beim nächsten Neustart zurückgesetzt. Bitte keine echten Bank- oder Zugangsdaten eingeben.
            </p>
          </div>
          {render_slot(@inner_block)}
        </div>
      </main>

      <div class="print:hidden">
        <.flash_group flash={@flash} />
      </div>

      <.hotkeys :if={@current_view} />
      <.help_panel :if={@help} help={@help} />
    </div>
    """
  end

  # Help for the current page, next to the content so the page stays usable.
  # Toggled by the floating button or the `h` hotkey (it clicks the button).
  attr :help, :any, required: true

  defp help_panel(assigns) do
    ~H"""
    <button
      id="help-toggle"
      type="button"
      phx-click={toggle_help()}
      class="fixed bottom-4 right-4 z-40 grid size-10 cursor-pointer place-items-center rounded-full bg-[var(--bg-elevated)] text-strong shadow-[var(--card-shadow)] ring-1 ring-[var(--border)] transition hover:bg-[var(--bg-soft)] print:hidden"
    >
      <.icon name="hero-question-mark-circle" class="size-5" />
      <span class="sr-only">Hilfe zu dieser Seite</span>
    </button>
    <aside
      id="help-panel"
      aria-label="Hilfe"
      phx-window-keydown={hide_help()}
      phx-key="Escape"
      class="fixed inset-y-0 right-0 z-50 hidden w-[min(24rem,100%)] overflow-y-auto border-l border-[var(--border)] bg-[var(--bg-elevated)] px-5 pb-8 pt-4 text-strong shadow-[var(--card-shadow)] print:hidden"
    >
      <div class="flex items-center justify-between">
        <span class="text-xs font-medium uppercase tracking-wide text-muted">Hilfe</span>
        <button
          id="help-close"
          type="button"
          phx-click={hide_help()}
          class="grid size-8 cursor-pointer place-items-center rounded-full transition hover:bg-[var(--bg-soft)]"
        >
          <.icon name="hero-x-mark" class="size-4" />
          <span class="sr-only">Hilfe schließen</span>
        </button>
      </div>
      <div id="help-content" class="help-content">{@help}</div>
    </aside>
    """
  end

  defp toggle_help do
    JS.toggle(
      to: "#help-panel",
      in: {"transition ease-out duration-150", "translate-x-full", "translate-x-0"},
      out: {"transition ease-in duration-100", "translate-x-0", "translate-x-full"}
    )
  end

  defp hide_help do
    JS.hide(
      to: "#help-panel",
      transition: {"transition ease-in duration-100", "translate-x-0", "translate-x-full"}
    )
  end

  # Global keyboard shortcuts. Each row's data attributes drive the `Hotkeys`
  # hook in app.js, so this table is also the help dialog (`?`). "|" separates
  # alternative keys; `static` rows only document keys handled elsewhere
  # (Enter on the focused row, Escape by the details column).
  @hotkeys [
    {"Navigation",
     [
       {"g d", "Übersicht", navigate: "/dashboard"},
       {"g t", "Transaktionen", navigate: "/transactions"},
       {"g k", "Konten", navigate: "/accounts"},
       {"g r", "Auswertungen", navigate: "/reports"},
       {"g z", "Zahlungen", navigate: "/payments"},
       {"g p", "Depots", navigate: "/depots"},
       {"g l", "Liquidität", navigate: "/liquiditaet"},
       {"g e", "Einstellungen", navigate: "/einstellungen"}
     ]},
    {"Aktionen",
     [
       {"/", "Transaktionen durchsuchen", path: "/transactions", focus: "transaction-search"},
       {"n", "Umsatz hinzufügen", path: "/transactions", click: "new-transaction"},
       {"u", "Überweisung anlegen", path: "/payments", click: "new-payment"},
       {"s", "Konten synchronisieren", push: "hotkey_sync_all"},
       {"h", "Hilfe zur Seite", click: "help-toggle"},
       {"?", "Diese Übersicht", help: "true"}
     ]},
    {"Transaktionsliste",
     [
       {"j|ArrowDown", "Nächster Umsatz", list: "next"},
       {"k|ArrowUp", "Vorheriger Umsatz", list: "prev"},
       {"Enter", "Details öffnen", static: true},
       {"Escape", "Details schließen", static: true},
       {"c", "Kategorie wählen", list: "category"},
       {"t", "Tags bearbeiten", list: "tags"},
       {"o", "Notiz bearbeiten", list: "note"},
       {"a", "Splitten", list: "split"}
     ]}
  ]

  @key_labels %{"ArrowDown" => "↓", "ArrowUp" => "↑", "Escape" => "Esc"}

  defp hotkeys(assigns) do
    assigns = assign(assigns, groups: @hotkeys, key_labels: @key_labels)

    ~H"""
    <dialog
      id="hotkeys"
      phx-hook="Hotkeys"
      phx-update="ignore"
      aria-labelledby="hotkeys-title"
      class="m-auto w-[min(26rem,calc(100%-2rem))] rounded-2xl bg-[var(--bg-elevated)] p-5 text-strong shadow-[var(--card-shadow)] backdrop:bg-black/40 print:hidden"
    >
      <h2 id="hotkeys-title" class="text-[15px] font-semibold tracking-tight">Tastenkürzel</h2>
      <section :for={{title, keys} <- @groups} class="mt-4">
        <h3 class="text-xs font-medium uppercase tracking-wide text-muted">{title}</h3>
        <ul class="mt-1.5 divide-y divide-[var(--border)]">
          <li
            :for={{combo, label, opts} <- keys}
            data-hotkey={!opts[:static] && combo}
            data-navigate={opts[:navigate]}
            data-path={opts[:path]}
            data-focus={opts[:focus]}
            data-click={opts[:click]}
            data-push={opts[:push]}
            data-help={opts[:help]}
            data-list={opts[:list]}
            class="flex items-center justify-between py-1.5 text-[13px]"
          >
            <span>{label}</span>
            <span class="flex items-center gap-1">
              <%= for {alternative, index} <- Enum.with_index(String.split(combo, "|")) do %>
                <span :if={index > 0} class="text-xs text-muted">/</span>
                <kbd
                  :for={key <- String.split(alternative)}
                  class="min-w-6 rounded-md border border-[var(--border-strong)] bg-[var(--bg-soft)] px-1.5 py-0.5 text-center font-mono text-xs"
                >
                  {Map.get(@key_labels, key, key)}
                </kbd>
              <% end %>
            </span>
          </li>
        </ul>
      </section>
      <form method="dialog" class="mt-5 flex justify-end">
        <button class="inline-flex cursor-pointer items-center rounded-full bg-[var(--bg-soft)] px-3.5 py-1.5 text-[13px] font-medium text-strong transition hover:bg-[var(--border-strong)]">
          Schließen
        </button>
      </form>
    </dialog>
    """
  end

  attr :app_version, :string, default: nil

  defp brand(assigns) do
    ~H"""
    <.link navigate={~p"/dashboard"} class="flex items-center gap-2.5 px-2.5 lg:pb-5">
      <%!-- Same mark as the favicon, so tab and sidebar match. --%>
      <img src={~p"/images/favicon.svg"} alt="" class="size-7 rounded-lg shadow-sm" />
      <span class="text-[15px] font-semibold tracking-tight text-strong">Finance</span>
      <span
        :if={@app_version}
        id="app-version"
        class="ml-auto text-[11px] font-medium tabular-nums text-muted"
      >
        v{@app_version}
      </span>
    </.link>
    """
  end

  # The navigation is grouped by intent: what I have (Geld), what is coming
  # (Planen) and what happened (Verstehen). Rendered twice — in the desktop
  # sidebar and in the mobile menu — so element ids are prefixed with `id`.
  attr :id, :string, required: true
  attr :current_view, :atom, default: nil

  defp sidebar_nav(assigns) do
    ~H"""
    <nav id={@id} class="flex flex-1 flex-col gap-0.5">
      <.nav_link
        navigate={~p"/dashboard"}
        active={@current_view == FinanceWeb.DashboardLive}
        icon="hero-home"
        label="Übersicht"
      />

      <.nav_section label="Geld" />
      <.nav_link
        navigate={~p"/transactions"}
        active={@current_view == FinanceWeb.TransactionLive}
        icon="hero-list-bullet"
        label="Transaktionen"
      />
      <.nav_link
        navigate={~p"/accounts"}
        active={@current_view == FinanceWeb.AccountLive}
        icon="hero-credit-card"
        label="Konten"
      />
      <.nav_link
        navigate={~p"/depots"}
        active={@current_view in [FinanceWeb.DepotLive, FinanceWeb.TaxLive]}
        icon="hero-arrow-trending-up"
        label="Depots"
      />
      <.nav_link
        navigate={~p"/statements"}
        active={@current_view == FinanceWeb.StatementLive}
        icon="hero-document-text"
        label="Kontoauszüge"
      />

      <.nav_section label="Planen" />
      <.nav_link
        navigate={~p"/payments"}
        active={@current_view == FinanceWeb.PaymentsLive}
        icon="hero-paper-airplane"
        label="Zahlungen"
      />
      <.nav_link
        navigate={~p"/subscriptions"}
        active={@current_view == FinanceWeb.SubscriptionLive}
        icon="hero-arrow-path"
        label="Abos"
      />
      <.nav_link
        navigate={~p"/contracts"}
        active={@current_view == FinanceWeb.ContractLive}
        icon="hero-document-check"
        label="Verträge"
      />
      <.nav_link
        navigate={~p"/savings"}
        active={@current_view == FinanceWeb.SavingsLive}
        icon="hero-flag"
        label="Sparen"
      />
      <.nav_link
        navigate={~p"/liquiditaet"}
        active={@current_view == FinanceWeb.LiquidityLive}
        icon="hero-presentation-chart-line"
        label="Liquidität"
      />

      <.nav_section label="Verstehen" />
      <.nav_link
        navigate={~p"/reports"}
        active={@current_view == FinanceWeb.ReportLive}
        icon="hero-chart-pie"
        label="Auswertungen"
      />
      <.nav_link
        navigate={~p"/categories"}
        active={@current_view == FinanceWeb.CategoryLive}
        icon="hero-tag"
        label="Kategorien"
      />
      <.nav_link
        navigate={~p"/rules"}
        active={@current_view == FinanceWeb.RuleLive}
        icon="hero-funnel"
        label="Regeln"
      />
      <.nav_link
        navigate={~p"/merchants"}
        active={@current_view == FinanceWeb.MerchantLive}
        icon="hero-building-storefront"
        label="Händler"
      />

      <div class="mt-auto flex flex-col gap-0.5 pt-6">
        <.nav_link
          navigate={~p"/benachrichtigungen"}
          active={@current_view == FinanceWeb.NotificationLive}
          icon="hero-bell"
          label="Benachrichtigungen"
        />
        <.nav_link
          navigate={~p"/einstellungen"}
          active={@current_view == FinanceWeb.SettingsLive}
          icon="hero-cog-6-tooth"
          label="Einstellungen"
        />
        <details id={"#{@id}-interna"} open={@current_view == FinanceWeb.LogLive}>
          <summary class={[
            "flex cursor-pointer list-none items-center gap-2.5 rounded-lg px-2.5 py-1.5 text-[13px]",
            "text-strong transition hover:bg-[var(--nav-selected)]",
            "marker:hidden [&::-webkit-details-marker]:hidden"
          ]}>
            <.icon name="hero-wrench-screwdriver" class="size-[18px] text-[var(--accent)]" /> Interna
          </summary>
          <div class="ml-7 flex flex-col gap-0.5 py-0.5">
            <.link
              id={"#{@id}-interna-log"}
              navigate={~p"/interna/log"}
              class={[
                "rounded-lg px-2.5 py-1.5 text-[13px] text-strong transition hover:bg-[var(--nav-selected)]",
                @current_view == FinanceWeb.LogLive && "bg-[var(--nav-selected)] font-medium"
              ]}
            >
              Log
            </.link>
            <.link
              id={"#{@id}-interna-errors"}
              href={~p"/interna/errors"}
              class="rounded-lg px-2.5 py-1.5 text-[13px] text-strong transition hover:bg-[var(--nav-selected)]"
            >
              Error Tracker
            </.link>
          </div>
        </details>
        <.link
          href={~p"/users/log-out"}
          method="delete"
          class="flex items-center gap-2.5 rounded-lg px-2.5 py-1.5 text-[13px] text-strong transition hover:bg-[var(--nav-selected)]"
        >
          <.icon name="hero-arrow-right-start-on-rectangle" class="size-[18px] text-[var(--accent)]" />
          Abmelden
        </.link>
        <div class="flex items-center justify-between px-2.5 pt-3">
          <span class="text-[11px] font-semibold text-muted">Design</span>
          <.theme_toggle />
        </div>
      </div>
    </nav>
    """
  end

  attr :label, :string, required: true

  defp nav_section(assigns) do
    ~H"""
    <div class="px-2.5 pt-5 pb-1 text-[11px] font-semibold text-muted">{@label}</div>
    """
  end

  @doc """
  Sidebar navigation entry: accent-coloured icon plus label, a soft grey
  pill marks the current page.
  """
  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  attr :icon, :string, required: true
  attr :label, :string, required: true

  def nav_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      title={@label}
      aria-current={@active && "page"}
      class={[
        "flex items-center gap-2.5 rounded-lg px-2.5 py-1.5 text-[13px] text-strong transition",
        if(@active,
          do: "bg-[var(--nav-selected)] font-medium",
          else: "hover:bg-[var(--nav-selected)]"
        )
      ]}
    >
      <.icon name={@icon} class="size-[18px] shrink-0 text-[var(--accent)]" />
      <span>{@label}</span>
    </.link>
    """
  end

  defp app_version do
    case Application.spec(:finance_web, :vsn) do
      nil -> nil
      version -> to_string(version)
    end
  end

  @doc """
  Marketing-facing layout: sticky blurred header, content slot, site footer.
  Used by public pages (landing, about, pricing) that should NOT carry the
  in-app shell. In-app screens keep `app/1`.
  """
  attr :flash, :map, required: true
  attr :page, :atom, default: nil, doc: "marker for current page to highlight nav"
  slot :inner_block, required: true

  def marketing(assigns) do
    ~H"""
    <div class="bg-page min-h-screen">
      <header class={[
        "sticky top-0 z-40 border-b",
        "surface-nav",
        "shadow-sm shadow-zinc-900/[0.03]"
      ]}>
        <div class="mx-auto flex h-16 max-w-6xl items-center justify-between px-6 lg:px-8">
          <.link navigate={~p"/"} class="flex items-center gap-2.5">
            <img src={~p"/images/favicon.svg"} alt="" class="size-8 rounded-lg shadow-sm" />
            <span class="text-base font-semibold tracking-tight text-strong">Finance</span>
          </.link>

          <nav class="hidden items-center gap-1 md:flex">
            <.marketing_nav_link href="#features" active={@page == :features}>
              Features
            </.marketing_nav_link>
            <.marketing_nav_link href="#how-it-works" active={@page == :how}>
              Wie es funktioniert
            </.marketing_nav_link>
            <.marketing_nav_link navigate={~p"/users/log-in"} active={@page == :app}>
              Anmelden
            </.marketing_nav_link>
          </nav>

          <div class="flex items-center gap-3">
            <div class="hidden sm:block">
              <.theme_toggle />
            </div>
            <FinanceWeb.UI.ui_button navigate={~p"/users/register"} size="sm">
              Kostenlos starten <.icon name="hero-arrow-right-mini" class="size-4" />
            </FinanceWeb.UI.ui_button>
            <details class="relative md:hidden" id="mobile-nav">
              <summary class={[
                "list-none grid h-10 w-10 place-items-center rounded-lg cursor-pointer",
                "hover:bg-[var(--bg-soft)] marker:hidden [&::-webkit-details-marker]:hidden"
              ]}>
                <.icon name="hero-bars-3" class="size-5" />
                <span class="sr-only">Menü</span>
              </summary>
              <div class={[
                "absolute right-0 mt-2 w-64 rounded-2xl border border-faint p-2",
                "bg-[var(--bg-elevated)] shadow-xl shadow-zinc-900/10"
              ]}>
                <a
                  href="#features"
                  class="block rounded-lg px-3 py-2 text-sm hover:bg-[var(--bg-soft)]"
                >
                  Features
                </a>
                <a
                  href="#how-it-works"
                  class="block rounded-lg px-3 py-2 text-sm hover:bg-[var(--bg-soft)]"
                >
                  Wie es funktioniert
                </a>
                <.link
                  navigate={~p"/users/log-in"}
                  class="block rounded-lg px-3 py-2 text-sm hover:bg-[var(--bg-soft)]"
                >
                  Anmelden
                </.link>
                <div class="my-2 h-px bg-[var(--border-faint)]" />
                <div class="flex items-center justify-between px-3 py-2">
                  <span class="text-xs text-muted">Design</span>
                  <.theme_toggle />
                </div>
              </div>
            </details>
          </div>
        </div>
      </header>

      <main>
        {render_slot(@inner_block)}
      </main>

      <.site_footer />
      <.flash_group flash={@flash} />
    </div>
    """
  end

  attr :navigate, :string, default: nil
  attr :href, :string, default: nil
  attr :active, :boolean, default: false
  slot :inner_block, required: true

  defp marketing_nav_link(%{navigate: nil, href: href} = assigns) when not is_nil(href) do
    ~H"""
    <a
      href={@href}
      class={[
        "rounded-lg px-3 py-1.5 text-sm font-medium transition",
        if(@active,
          do: "text-[var(--accent)] bg-[var(--accent-soft)]",
          else: "text-default hover:text-strong hover:bg-[var(--bg-soft)]"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </a>
    """
  end

  defp marketing_nav_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      class={[
        "rounded-lg px-3 py-1.5 text-sm font-medium transition",
        if(@active,
          do: "text-[var(--accent)] bg-[var(--accent-soft)]",
          else: "text-default hover:text-strong hover:bg-[var(--bg-soft)]"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  defp site_footer(assigns) do
    ~H"""
    <footer class="border-t border-faint">
      <div class="mx-auto flex max-w-6xl flex-col items-center justify-between gap-4 px-6 py-10 sm:flex-row lg:px-8">
        <div class="flex items-center gap-2 text-sm text-muted">
          <img src={~p"/images/favicon.svg"} alt="" class="size-6 rounded-md" />
          <span>Finance · self-hosted, lokal, deutsch.</span>
        </div>
        <div class="flex items-center gap-5 text-sm text-muted">
          <a href="#features" class="hover:text-strong">Features</a>
          <a href="#how-it-works" class="hover:text-strong">Wie es funktioniert</a>
          <.link navigate={~p"/transactions"} class="hover:text-strong">App</.link>
        </div>
      </div>
    </footer>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
