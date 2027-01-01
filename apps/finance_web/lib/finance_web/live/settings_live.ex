defmodule FinanceWeb.SettingsLive do
  @moduledoc """
  The settings page (§11.3), reduced to the switches this installation can
  actually honour: scheduled account refreshes, the session lock, the payment
  defaults, the tax settings of the capital gains estimate, the notification
  channels and the account itself (email address and password).

  Preferences are stored per user in `Finance.UserSetting`; the account forms
  write through `Finance.Accounts`.
  """

  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Depots
  alias Finance.FundClass
  alias Finance.Notifications
  alias Finance.Notifier.Telegram
  alias Finance.Settings
  alias Finance.Tax
  alias Finance.Tax.Deductions
  alias Finance.Tax.Germany

  @tabs ~w(allgemein sicherheit zahlungen steuern benachrichtigungen konto)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       tabs: @tabs,
       email_form: nil,
       password_form: nil,
       current_email: nil,
       trigger_submit: false,
       sudo: false,
       telegram_admin?: FinanceWeb.UserAuth.maintenance_admin?(socket.assigns.current_scope.user)
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, load_tab(socket, tab(socket.assigns.live_action))}
  end

  defp tab(action), do: Atom.to_string(action)

  defp load_tab(socket, "konto") do
    user = socket.assigns.current_scope.user
    sudo? = Accounts.sudo_mode?(user, -10)

    socket
    |> assign(:tab, "konto")
    |> assign(:form, nil)
    |> assign(:sudo, sudo?)
    |> load_account_forms(user, sudo?)
  end

  defp load_tab(socket, "steuern") do
    scope = socket.assigns.current_scope
    settings = Settings.get_settings(scope)
    depots = Depots.list_depots(scope)
    funds = Tax.list_funds(scope)
    classes = Tax.fund_classes(scope)

    exemption_params =
      Map.new(
        depots,
        &{"depot_#{&1.id}", &1.exemption_order_eur && to_string(&1.exemption_order_eur)}
      )

    fund_params = Map.new(funds, &{&1.isin, Map.get(classes, &1.isin, "equity")})

    socket
    |> assign(:tab, "steuern")
    |> assign(:form, to_form(Settings.change_settings(settings)))
    |> assign(:depots, depots)
    |> assign(:exemption_form, to_form(exemption_params, as: :exemption))
    |> assign(:funds, funds)
    |> assign(:fund_form, to_form(fund_params, as: :fund_class))
    |> assign_fund_prices()
    |> assign_tax_items()
  end

  defp load_tab(socket, "benachrichtigungen") do
    channel = Notifications.get_telegram_channel()

    socket
    |> assign(:tab, "benachrichtigungen")
    |> assign(:form, nil)
    |> assign(:telegram, channel)
    |> assign(:telegram_form, to_form(Notifications.change_telegram_channel(channel)))
    |> assign(:telegram_env?, Telegram.env_configured?())
  end

  defp load_tab(socket, "sicherheit") do
    settings = Settings.get_settings(socket.assigns.current_scope)

    socket
    |> assign(:tab, "sicherheit")
    |> assign(:form, to_form(Settings.change_settings(settings)))
    |> assign(:mcp_tokens, Accounts.list_mcp_tokens(socket.assigns.current_scope.user))
    |> assign(:new_mcp_token, nil)
  end

  defp load_tab(socket, tab) do
    settings = Settings.get_settings(socket.assigns.current_scope)

    socket
    |> assign(:tab, tab)
    |> assign(:form, to_form(Settings.change_settings(settings)))
  end

  defp assign_fund_prices(socket) do
    prices = Tax.list_fund_prices(socket.assigns.current_scope)
    params = Map.new(prices, &{fund_price_key(&1), &1.price_eur && to_string(&1.price_eur)})

    socket
    |> assign(:fund_prices, prices)
    |> assign(:fund_price_form, to_form(params, as: :fund_price))
  end

  defp fund_price_key(%{isin: isin, year: year}), do: "#{isin}_#{year}"

  defp fund_price_label(price) do
    source = if price.source == "yahoo", do: " · Yahoo", else: ""
    "#{price.name} (#{price.isin}) · 31.12.#{price.year}#{source}"
  end

  # Writes only changed prices, so a fetched one keeps its source; a blank
  # field deletes the price. Returns :ok or :error (a value is not a price).
  defp save_fund_prices(scope, prices, params) do
    Enum.reduce(prices, :ok, fn price, result ->
      value =
        params |> Map.get(fund_price_key(price), "") |> String.trim() |> String.replace(",", ".")

      if save_fund_price(scope, price, value) == :ok, do: result, else: :error
    end)
  end

  defp save_fund_price(scope, price, "") do
    if price.price_eur, do: Tax.delete_fund_price(scope, price.isin, price.year)
    :ok
  end

  defp save_fund_price(scope, price, value) do
    cond do
      same_price?(value, price.price_eur) -> :ok
      match?({:ok, _}, Tax.put_fund_price(scope, price.isin, price.year, value)) -> :ok
      true -> :error
    end
  end

  defp same_price?(_value, nil), do: false

  defp same_price?(value, price) do
    case Decimal.parse(value) do
      {decimal, ""} -> Decimal.equal?(decimal, price)
      _ -> false
    end
  end

  defp assign_tax_items(socket) do
    categories = Deductions.categories(socket.assigns.current_scope)
    params = Map.new(categories, &{to_string(&1.id), &1.tax_item || ""})

    socket
    |> assign(:tax_categories, categories)
    |> assign(:tax_item_form, to_form(params, as: :tax_item))
  end

  defp tax_item_options,
    do: [{"—", ""} | Enum.map(Deductions.items(), &{"#{&1.label} (#{&1.reference})", &1.key})]

  # Sum of all Freistellungsaufträge, for the warning above the allowance.
  defp exemption_total(depots) do
    depots
    |> Enum.map(&(&1.exemption_order_eur || Decimal.new(0)))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  defp allowance(form), do: Germany.allowance(%{joint: form[:tax_joint].value in [true, "true"]})

  defp fund_class_options,
    do: Enum.map(FundClass.classes(), &{fund_class_label(&1), &1})

  defp fund_class_label("equity"), do: "Aktienfonds (30 % frei)"
  defp fund_class_label("mixed"), do: "Mischfonds (15 % frei)"
  defp fund_class_label("none"), do: "Sonstiger Fonds (keine Teilfreistellung)"

  defp format_eur(amount), do: "#{amount |> Decimal.round(2) |> Decimal.to_string(:normal)} €"

  defp load_account_forms(socket, _user, false), do: socket

  defp load_account_forms(socket, user, true) do
    socket
    |> assign(:current_email, user.email)
    |> assign(:email_form, to_form(Accounts.change_user_email(user, %{}, validate_unique: false)))
    |> assign(
      :password_form,
      to_form(Accounts.change_user_password(user, %{}, hash_password: false))
    )
  end

  @impl true
  def handle_event("save", %{"user_setting" => attrs}, socket) do
    case Settings.update_settings(socket.assigns.current_scope, attrs) do
      {:ok, settings} ->
        socket =
          socket
          |> assign(:form, to_form(Settings.change_settings(settings)))
          |> put_flash(:info, "Einstellungen gespeichert.")

        # The lock hook lives in the root layout and is only rendered from the
        # connection assigns, so a full reload is needed for it to pick up the
        # new switches.
        if socket.assigns.tab == "sicherheit" do
          {:noreply, redirect(socket, to: ~p"/einstellungen/sicherheit")}
        else
          {:noreply, socket}
        end

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("create_mcp_token", params, socket) do
    user = socket.assigns.current_scope.user
    {token, _} = Accounts.create_mcp_token(user, write: params["write"] == "true")

    {:noreply,
     socket
     |> assign(:new_mcp_token, token)
     |> assign(:mcp_tokens, Accounts.list_mcp_tokens(user))}
  end

  def handle_event("delete_mcp_token", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user
    Accounts.delete_mcp_token(user, String.to_integer(id))

    {:noreply,
     socket
     |> assign(:new_mcp_token, nil)
     |> assign(:mcp_tokens, Accounts.list_mcp_tokens(user))
     |> put_flash(:info, "MCP-Token widerrufen.")}
  end

  def handle_event("save_exemptions", %{"exemption" => params}, socket) do
    amounts =
      for {"depot_" <> id, amount} <- params, into: %{}, do: {id, String.trim(amount)}

    case Tax.update_exemption_orders(socket.assigns.current_scope, amounts) do
      {:ok, _} ->
        {:noreply,
         socket |> load_tab("steuern") |> put_flash(:info, "Freistellungsaufträge gespeichert.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Bitte Beträge zwischen 0 und 2.000 € eingeben.")}
    end
  end

  def handle_event("save_tax_items", %{"tax_item" => params}, socket) do
    socket =
      case Deductions.put_items(socket.assigns.current_scope, params) do
        :ok -> put_flash(socket, :info, "Steuerposten gespeichert.")
        {:error, :unknown_item} -> put_flash(socket, :error, "Unbekannter Steuerposten.")
      end

    {:noreply, assign_tax_items(socket)}
  end

  def handle_event("save_fund_prices", %{"fund_price" => params}, socket) do
    scope = socket.assigns.current_scope

    socket =
      case save_fund_prices(scope, socket.assigns.fund_prices, params) do
        :ok -> put_flash(socket, :info, "Fondskurse gespeichert.")
        :error -> put_flash(socket, :error, "Bitte Kurse größer als 0 eingeben.")
      end

    {:noreply, assign_fund_prices(socket)}
  end

  def handle_event("fetch_fund_prices", _params, socket) do
    %{fetched: fetched, missing: missing} = Tax.fetch_fund_prices(socket.assigns.current_scope)

    message =
      if missing == 0,
        do: "#{fetched} Fondskurse abgerufen.",
        else: "#{fetched} Fondskurse abgerufen, #{missing} nicht gefunden."

    {:noreply, socket |> assign_fund_prices() |> put_flash(:info, message)}
  end

  def handle_event("save_fund_classes", %{"fund_class" => params}, socket) do
    scope = socket.assigns.current_scope
    Enum.each(params, fn {isin, class} -> {:ok, _} = Tax.put_fund_class(scope, isin, class) end)

    {:noreply, socket |> load_tab("steuern") |> put_flash(:info, "Fondsklassen gespeichert.")}
  end

  # The Telegram channel is shared by the whole instance, so only admins may
  # change or test it. The form is hidden for others; this stops crafted events.
  def handle_event(event, _params, socket)
      when event in ["save_telegram", "test_telegram"] and
             not socket.assigns.telegram_admin? do
    {:noreply, put_flash(socket, :error, "Nur Administratoren können Telegram einrichten.")}
  end

  def handle_event("save_telegram", %{"telegram_channel" => attrs}, socket) do
    case Notifications.update_telegram_channel(socket.assigns.telegram, attrs) do
      {:ok, _channel} ->
        {:noreply,
         socket |> load_tab("benachrichtigungen") |> put_flash(:info, "Telegram gespeichert.")}

      {:error, changeset} ->
        {:noreply, assign(socket, :telegram_form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("test_telegram", _params, socket) do
    socket =
      case Notifications.send_telegram_test() do
        :ok -> put_flash(socket, :info, "Testnachricht gesendet. Schau in Telegram nach.")
        {:error, reason} -> put_flash(socket, :error, telegram_error(reason))
      end

    {:noreply, socket}
  end

  def handle_event("validate_email", %{"user" => attrs}, socket) do
    email_form =
      socket.assigns.current_scope.user
      |> Accounts.change_user_email(attrs, validate_unique: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :email_form, email_form)}
  end

  def handle_event("update_email", %{"user" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    if Accounts.sudo_mode?(user, -10) do
      case Accounts.change_user_email(user, attrs) do
        %{valid?: true} = changeset ->
          Accounts.deliver_user_update_email_instructions(
            Ecto.Changeset.apply_action!(changeset, :insert),
            user.email,
            &url(~p"/users/settings/confirm-email/#{&1}")
          )

          info = "Ein Bestätigungslink wurde an die neue Adresse geschickt."
          {:noreply, put_flash(socket, :info, info)}

        changeset ->
          {:noreply, assign(socket, :email_form, to_form(changeset, action: :insert))}
      end
    else
      {:noreply, put_flash(socket, :error, "Bitte melde dich erneut an.")}
    end
  end

  def handle_event("validate_password", %{"user" => attrs}, socket) do
    password_form =
      socket.assigns.current_scope.user
      |> Accounts.change_user_password(attrs, hash_password: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :password_form, password_form)}
  end

  def handle_event("update_password", %{"user" => attrs}, socket) do
    user = socket.assigns.current_scope.user

    if Accounts.sudo_mode?(user, -10) do
      case Accounts.change_user_password(user, attrs, hash_password: false) do
        %{valid?: true} = changeset ->
          {:noreply, assign(socket, trigger_submit: true, password_form: to_form(changeset))}

        changeset ->
          {:noreply, assign(socket, :password_form, to_form(changeset, action: :insert))}
      end
    else
      {:noreply, put_flash(socket, :error, "Bitte melde dich erneut an.")}
    end
  end

  defp tab_path("allgemein"), do: ~p"/einstellungen"
  defp tab_path("sicherheit"), do: ~p"/einstellungen/sicherheit"
  defp tab_path("zahlungen"), do: ~p"/einstellungen/zahlungen"
  defp tab_path("steuern"), do: ~p"/einstellungen/steuern"
  defp tab_path("benachrichtigungen"), do: ~p"/einstellungen/benachrichtigungen"
  defp tab_path("konto"), do: ~p"/einstellungen/konto"

  defp tab_label("allgemein"), do: "Allgemein"
  defp tab_label("sicherheit"), do: "Sicherheit"
  defp tab_label("zahlungen"), do: "Zahlungen"
  defp tab_label("steuern"), do: "Steuern"
  defp tab_label("benachrichtigungen"), do: "Benachrichtigungen"
  defp tab_label("konto"), do: "Konto"

  defp telegram_error(:not_configured),
    do: "Telegram ist nicht eingerichtet oder ausgeschaltet."

  defp telegram_error({:http_status, 401}),
    do: "Telegram lehnt den Bot-Token ab. Prüfe ihn bei @BotFather."

  defp telegram_error({:http_status, status}) when status in [400, 403],
    do:
      "Telegram kennt diesen Chat nicht. Prüfe die Chat-ID und schreib dem Bot vorher einmal eine Nachricht."

  defp telegram_error(_reason), do: "Telegram ist gerade nicht erreichbar."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Einstellungen
        <:subtitle>Verhalten dieser Installation für dein Konto</:subtitle>
      </.header>

      <nav id="settings-tabs" class="mb-6 flex gap-1 overflow-x-auto border-b border-base-300">
        <.link
          :for={tab <- @tabs}
          id={"settings-tab-#{tab}"}
          patch={tab_path(tab)}
          class={[
            "-mb-px whitespace-nowrap border-b-2 px-3 py-2 text-sm transition-colors",
            if(tab == @tab,
              do: "border-primary font-medium text-base-content",
              else: "border-transparent text-base-content/60 hover:text-base-content"
            )
          ]}
        >
          {tab_label(tab)}
        </.link>
      </nav>

      <%= cond do %>
        <% @tab == "konto" -> %>
          <%= if @sudo do %>
            <section class="rounded-lg border border-base-300 bg-base-100 p-4">
              <h2 class="mb-3 text-sm font-medium">E-Mail-Adresse</h2>

              <.form
                for={@email_form}
                id="email_form"
                phx-submit="update_email"
                phx-change="validate_email"
              >
                <.input
                  field={@email_form[:email]}
                  type="email"
                  label="E-Mail"
                  autocomplete="username"
                  spellcheck="false"
                  required
                />
                <.button variant="primary" phx-disable-with="Wird geändert …">
                  E-Mail ändern
                </.button>
              </.form>
            </section>

            <section class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4">
              <h2 class="mb-3 text-sm font-medium">Passwort</h2>

              <.form
                for={@password_form}
                id="password_form"
                action={~p"/users/update-password"}
                method="post"
                phx-change="validate_password"
                phx-submit="update_password"
                phx-trigger-action={@trigger_submit}
              >
                <input
                  name={@password_form[:email].name}
                  type="hidden"
                  id="hidden_user_email"
                  spellcheck="false"
                  value={@current_email}
                />
                <.input
                  field={@password_form[:password]}
                  type="password"
                  label="Neues Passwort"
                  autocomplete="new-password"
                  spellcheck="false"
                  required
                />
                <.input
                  field={@password_form[:password_confirmation]}
                  type="password"
                  label="Neues Passwort wiederholen"
                  autocomplete="new-password"
                  spellcheck="false"
                />
                <.button variant="primary" phx-disable-with="Wird gespeichert …">
                  Passwort speichern
                </.button>
              </.form>
            </section>
          <% else %>
            <section class="rounded-lg border border-base-300 bg-base-100 p-4">
              <h2 class="mb-1 text-sm font-medium">Erneut anmelden</h2>
              <p class="mb-3 text-xs text-base-content/60">
                Aus Sicherheitsgründen kannst du E-Mail-Adresse und Passwort nur direkt nach
                der Anmeldung ändern. Melde dich erneut an, um die Formulare freizuschalten.
              </p>
              <.link navigate={~p"/users/log-in"} class="link text-sm">Zur Anmeldung</.link>
            </section>
          <% end %>

          <div
            :if={FinanceWeb.UserAuth.maintenance_admin?(@current_scope.user)}
            class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
          >
            <h2 class="text-sm font-medium">Datenbank</h2>
            <p class="mt-1 text-xs text-base-content/60">
              Sicherungen, Integritätsprüfung, Reparatur und Verschlüsselung.
            </p>
            <.link navigate={~p"/einstellungen/datenbank"} class="link mt-2 inline-block text-sm">
              Datenbank & Sicherung öffnen
            </.link>
          </div>
        <% @tab == "benachrichtigungen" -> %>
          <.telegram_section
            form={@telegram_form}
            channel={@telegram}
            env?={@telegram_env?}
            admin?={FinanceWeb.UserAuth.maintenance_admin?(@current_scope.user)}
          />
        <% true -> %>
          <.form for={@form} id={"settings-#{@tab}"} phx-submit="save" class="space-y-6">
            <%= if @tab == "allgemein" do %>
              <section class="rounded-lg border border-base-300 bg-base-100 p-4">
                <h2 class="mb-3 text-sm font-medium">Konten</h2>

                <.input
                  field={@form[:auto_refresh_accounts]}
                  type="checkbox"
                  label="Konten automatisch aktualisieren"
                />
                <p class="text-xs text-base-content/60">
                  Wenn eingeschaltet, werden aktive PSD2-Verbindungen alle zwölf Stunden im
                  Hintergrund abgeglichen. „Jetzt synchronisieren“ an einer Verbindung bleibt
                  unabhängig davon möglich.
                </p>
              </section>
            <% end %>

            <%= if @tab == "sicherheit" do %>
              <section class="rounded-lg border border-base-300 bg-base-100 p-4">
                <h2 class="mb-1 text-sm font-medium">Passwort</h2>
                <p class="mb-3 text-xs text-base-content/60">
                  E-Mail-Adresse und Passwort ändern.
                </p>
                <.link patch={~p"/einstellungen/konto"} class="link text-sm">
                  Konto & Passwort öffnen
                </.link>
              </section>

              <section class="rounded-lg border border-base-300 bg-base-100 p-4">
                <h2 class="mb-1 text-sm font-medium">Sperren</h2>
                <p class="mb-3 text-xs text-base-content/60">
                  Die Ansicht wird gesperrt und erst nach Eingabe des Passworts wieder freigegeben.
                </p>

                <.input
                  field={@form[:lock_on_inactivity]}
                  type="checkbox"
                  label="Nach Inaktivität sperren"
                />
                <.input
                  field={@form[:lock_after_minutes]}
                  type="number"
                  label="Minuten bis zur Sperre"
                  min="1"
                  max="1440"
                  step="1"
                  required
                />

                <.input
                  field={@form[:lock_on_hidden]}
                  type="checkbox"
                  label="Sperren, wenn das Fenster im Hintergrund ist"
                />
                <p class="text-xs text-base-content/60">
                  Wirkt nach 30 Sekunden in einem ausgeblendeten oder nicht fokussierten Fenster.
                  Das deckt auch Bildschirmschoner und Systemsperre ab, soweit der Browser sie
                  meldet.
                </p>
                <p class="text-xs text-base-content/60">
                  Beim Schließen des Fensters oder des letzten Tabs wird unabhängig von diesen
                  Einstellungen gesperrt.
                </p>
              </section>
            <% end %>

            <%= if @tab == "zahlungen" do %>
              <section class="rounded-lg border border-base-300 bg-base-100 p-4">
                <h2 class="mb-3 text-sm font-medium">Standardaktion</h2>

                <.input
                  field={@form[:save_in_outbox]}
                  type="checkbox"
                  label="Zahlungen standardmäßig im Ausgangskorb speichern"
                />
                <p class="text-xs text-base-content/60">
                  Neue Überweisungen bleiben dann zunächst lokal und können später gesendet
                  werden. Ohne die Option ist „Sofort zur Bankfreigabe“ die voreingestellte
                  Aktion; beides bleibt wählbar.
                </p>

                <.input
                  field={@form[:send_with_double_click]}
                  type="checkbox"
                  label="Vorlagen standardmäßig mit Doppelklick abschicken"
                />
                <p class="text-xs text-base-content/60">
                  Mit Option öffnet ein Doppelklick auf eine Vorlage die Zahlung zur Bestätigung,
                  ohne Option das bearbeitbare Zahlungsformular.
                </p>
              </section>
            <% end %>

            <%= if @tab == "steuern" do %>
              <section class="rounded-lg border border-base-300 bg-base-100 p-4">
                <h2 class="mb-1 text-sm font-medium">Veranlagung</h2>
                <p class="mb-3 text-xs text-base-content/60">
                  Grundlage der Steuerschätzung für deine Depots. Eine Schätzung, keine Steuerberatung.
                </p>

                <.input
                  field={@form[:tax_joint]}
                  type="checkbox"
                  label="Zusammenveranlagt (Sparer-Pauschbetrag 2.000 € statt 1.000 €)"
                />
                <.input
                  field={@form[:church_tax]}
                  type="select"
                  label="Kirchensteuer"
                  options={[{"Keine", "none"}, {"8 %", "8"}, {"9 %", "9"}]}
                />
              </section>
            <% end %>

            <div class="flex gap-2">
              <button
                type="submit"
                class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
              >
                Speichern
              </button>
            </div>
          </.form>

          <.mcp_section :if={@tab == "sicherheit"} tokens={@mcp_tokens} new_token={@new_mcp_token} />

          <%= if @tab == "steuern" do %>
            <section
              id="tax-exemption-orders"
              class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
            >
              <h2 class="mb-1 text-sm font-medium">Freistellungsaufträge</h2>
              <p class="mb-3 text-xs text-base-content/60">
                Wie viel vom Sparer-Pauschbetrag du welcher Bank freigegeben hast.
              </p>

              <p :if={@depots == []} class="text-sm text-base-content/60">
                Noch keine Depots angelegt.
              </p>

              <.form
                :if={@depots != []}
                for={@exemption_form}
                id="exemption-form"
                phx-submit="save_exemptions"
              >
                <.input
                  :for={depot <- @depots}
                  field={@exemption_form["depot_#{depot.id}"]}
                  type="number"
                  label={depot.name}
                  min="0"
                  max="2000"
                  step="0.01"
                  placeholder="0"
                />

                <p
                  :if={Decimal.gt?(exemption_total(@depots), allowance(@form))}
                  id="exemption-warning"
                  class="mb-3 rounded-md bg-warning/15 px-3 py-2 text-xs text-warning-content"
                >
                  Die Freistellungsaufträge ({format_eur(exemption_total(@depots))}) übersteigen
                  den Sparer-Pauschbetrag von {format_eur(allowance(@form))}.
                </p>

                <button
                  type="submit"
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
                >
                  Freistellungsaufträge speichern
                </button>
              </.form>
            </section>

            <section
              id="tax-deduction-items"
              class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
            >
              <h2 class="mb-1 text-sm font-medium">Absetzbare Ausgaben</h2>
              <p class="mb-3 text-xs text-base-content/60">
                Ordne Kategorien einem Steuerposten zu, z. B. „Spenden“ den Spenden. Die Summen je
                Jahr stehen unter <.link
                  navigate={~p"/depots/steuern"}
                  class="text-primary hover:underline"
                >Steuern</.link>.
                Keine Steuerberatung: Prüfe die Summen selbst.
              </p>

              <p :if={@tax_categories == []} class="text-sm text-base-content/60">
                Noch keine Kategorien angelegt.
              </p>

              <.form
                :if={@tax_categories != []}
                for={@tax_item_form}
                id="tax-item-form"
                phx-submit="save_tax_items"
              >
                <.input
                  :for={category <- @tax_categories}
                  field={@tax_item_form[to_string(category.id)]}
                  type="select"
                  label={category.name}
                  options={tax_item_options()}
                />

                <button
                  type="submit"
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
                >
                  Steuerposten speichern
                </button>
              </.form>
            </section>

            <section
              id="tax-fund-classes"
              class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
            >
              <h2 class="mb-1 text-sm font-medium">Fondsklassen</h2>
              <p class="mb-3 text-xs text-base-content/60">
                Bestimmt die Teilfreistellung. Fonds ohne Angabe gelten als Aktienfonds.
              </p>

              <p :if={@funds == []} class="text-sm text-base-content/60">
                Keine Fonds oder ETFs im Bestand oder in den Trades.
              </p>

              <.form
                :if={@funds != []}
                for={@fund_form}
                id="fund-class-form"
                phx-submit="save_fund_classes"
              >
                <.input
                  :for={fund <- @funds}
                  field={@fund_form[fund.isin]}
                  type="select"
                  label={"#{fund.name} (#{fund.isin})"}
                  options={fund_class_options()}
                />

                <button
                  type="submit"
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
                >
                  Fondsklassen speichern
                </button>
              </.form>
            </section>

            <section
              id="tax-fund-prices"
              class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4"
            >
              <div class="mb-1 flex items-center justify-between gap-2">
                <h2 class="text-sm font-medium">Fondskurse zum Jahresende</h2>
                <button
                  :if={Enum.any?(@fund_prices, &is_nil(&1.price_eur))}
                  type="button"
                  id="fetch-fund-prices"
                  phx-click="fetch_fund_prices"
                  phx-disable-with="Rufe ab …"
                  class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition-colors hover:bg-base-200"
                >
                  Fehlende Kurse abrufen
                </button>
              </div>
              <p class="mb-3 text-xs text-base-content/60">
                Für die Vorabpauschale: Kurs eines Anteils in Euro am letzten Handelstag des
                Jahres. Fehlende Kurse werden täglich bei Yahoo gesucht; ein eigener Wert ersetzt
                den abgerufenen.
              </p>

              <p :if={@fund_prices == []} class="text-sm text-base-content/60">
                Keine Fonds, für die eine Vorabpauschale anfällt.
              </p>

              <.form
                :if={@fund_prices != []}
                for={@fund_price_form}
                id="fund-price-form"
                phx-submit="save_fund_prices"
              >
                <.input
                  :for={price <- @fund_prices}
                  field={@fund_price_form[fund_price_key(price)]}
                  type="text"
                  inputmode="decimal"
                  label={fund_price_label(price)}
                  placeholder="fehlt"
                />

                <button
                  type="submit"
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
                >
                  Fondskurse speichern
                </button>
              </.form>
            </section>
          <% end %>
      <% end %>
    </Layouts.app>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :channel, Finance.Notifications.TelegramChannel, required: true
  attr :env?, :boolean, required: true
  attr :admin?, :boolean, required: true

  defp telegram_section(assigns) do
    ~H"""
    <section id="telegram-channel" class="rounded-lg border border-base-300 bg-base-100 p-4">
      <div class="mb-1 flex items-center justify-between gap-3">
        <h2 class="text-sm font-medium">Telegram</h2>
        <span
          id="telegram-status"
          class={[
            "rounded-full px-2 py-0.5 text-xs font-medium",
            telegram_status_class(telegram_status(@channel, @env?))
          ]}
        >
          {telegram_status_label(telegram_status(@channel, @env?))}
        </span>
      </div>
      <p class="mb-3 text-xs text-base-content/60">
        Gilt für die ganze Installation. Welche Meldungen verschickt werden, legst du unter
        <.link navigate={~p"/benachrichtigungen"} class="link">Benachrichtigungen</.link> fest.
      </p>

      <p
        :if={telegram_status(@channel, @env?) == :environment}
        class="mb-3 rounded-md bg-base-200 px-3 py-2 text-xs text-base-content/70"
      >
        Zurzeit kommen Bot-Token und Chat-ID aus TELEGRAM_BOT_TOKEN und TELEGRAM_CHAT_ID.
        Sobald du hier speicherst, gilt diese Einstellung.
      </p>

      <%= if @admin? do %>
        <details class="mb-3 text-xs text-base-content/70">
          <summary class="cursor-pointer select-none">So richtest du den Bot ein</summary>
          <ol class="mt-2 list-decimal space-y-1 pl-5">
            <li>
              In Telegram <span class="font-mono">@BotFather</span>
              öffnen, <span class="font-mono">/newbot</span> senden und den Bot-Token kopieren.
            </li>
            <li>Dem neuen Bot einmal eine beliebige Nachricht schreiben.</li>
            <li>
              <span class="font-mono break-all">
                https://api.telegram.org/bot&lt;TOKEN&gt;/getUpdates
              </span>
              aufrufen und unter „chat“ den Wert von „id“ als Chat-ID übernehmen.
            </li>
          </ol>
        </details>

        <.form for={@form} id="telegram-form" phx-submit="save_telegram">
          <.input field={@form[:enabled]} type="checkbox" label="Meldungen per Telegram senden" />
          <.input
            field={@form[:bot_token]}
            type="password"
            value=""
            label="Bot-Token"
            autocomplete="off"
            spellcheck="false"
            placeholder={
              if(@channel.bot_token,
                do: "gespeichert – leer lassen, um ihn zu behalten",
                else: "123456789:AA…"
              )
            }
          />
          <.input
            field={@form[:chat_id]}
            type="text"
            label="Chat-ID"
            autocomplete="off"
            spellcheck="false"
            placeholder="z. B. 123456789"
          />

          <div class="flex flex-wrap gap-2">
            <button
              type="submit"
              id="save-telegram"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              id="test-telegram"
              phx-click="test_telegram"
              phx-disable-with="Wird gesendet …"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium transition hover:bg-base-200"
            >
              Testnachricht senden
            </button>
          </div>
        </.form>
      <% else %>
        <p class="text-xs text-base-content/60">
          Nur Administratoren können den Kanal ändern.
        </p>
      <% end %>
    </section>
    """
  end

  attr :tokens, :list, required: true
  attr :new_token, :string, default: nil

  defp mcp_section(assigns) do
    ~H"""
    <section id="mcp-tokens" class="mt-6 rounded-lg border border-base-300 bg-base-100 p-4">
      <div class="mb-1 flex flex-wrap items-center justify-between gap-3">
        <h2 class="text-sm font-medium">MCP-Zugang</h2>
        <div class="flex flex-wrap gap-2">
          <button
            type="button"
            id="create-mcp-token"
            phx-click="create_mcp_token"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium transition hover:bg-base-200"
          >
            Token erzeugen
          </button>
          <button
            type="button"
            id="create-mcp-write-token"
            phx-click="create_mcp_token"
            phx-value-write="true"
            data-confirm="Token mit Schreibzugriff erzeugen? Clients damit können Kategorien setzen, anlegen, umbenennen, verschieben, zusammenlegen und löschen, Regeln anlegen, Händler-Logos laden sowie Notizen und Tags ändern."
            class="rounded-md border border-warning/50 px-3 py-1.5 text-sm font-medium transition hover:bg-warning/10"
          >
            Token mit Schreibzugriff
          </button>
        </div>
      </div>
      <p class="mb-3 text-xs text-base-content/60">
        Mit einem Token können MCP-Clients wie Claude Code deine Konten, Buchungen, Depots, Abos
        und Regeln lesen. Ein normaler Token ändert nichts; ein Token mit Schreibzugriff darf
        zusätzlich Kategorien setzen, Regeln anlegen sowie Notizen und Tags ändern. Ein Token
        gilt, bis du ihn widerrufst; eine Passwortänderung widerruft alle Tokens.
      </p>

      <div
        :if={@new_token}
        id="new-mcp-token"
        class="mb-3 rounded-md border border-warning/40 bg-warning/10 p-3 text-xs"
      >
        <p class="mb-2 font-medium">
          Kopiere den Token jetzt – er wird nur dieses eine Mal angezeigt.
        </p>
        <code class="block break-all rounded bg-base-200 px-2 py-1 font-mono">{@new_token}</code>
        <p class="mt-3 mb-1 text-base-content/70">Einrichten in Claude Code:</p>
        <code class="block break-all rounded bg-base-200 px-2 py-1 font-mono">
          claude mcp add --transport http finance {url(~p"/mcp")} --header "Authorization: Bearer {@new_token}"
        </code>
      </div>

      <ul id="mcp-token-list" class="divide-y divide-base-300 text-sm">
        <li :if={@tokens == []} class="py-2 text-xs text-base-content/60">Noch kein Token.</li>
        <li
          :for={token <- @tokens}
          id={"mcp-token-#{token.id}"}
          class="flex items-center justify-between gap-3 py-2"
        >
          <span class="text-xs text-base-content/70">
            Erzeugt am {Calendar.strftime(token.inserted_at, "%d.%m.%Y %H:%M")} UTC ·
            <span class={Accounts.mcp_write_token?(token) && "font-medium text-warning"}>
              {if Accounts.mcp_write_token?(token), do: "Lesen und schreiben", else: "Nur lesen"}
            </span>
          </span>
          <button
            type="button"
            id={"delete-mcp-token-#{token.id}"}
            phx-click="delete_mcp_token"
            phx-value-id={token.id}
            data-confirm="Token widerrufen? Clients mit diesem Token verlieren den Zugriff."
            class="rounded-md px-2 py-1 text-xs font-medium text-error transition hover:bg-error/10"
          >
            Widerrufen
          </button>
        </li>
      </ul>
    </section>
    """
  end

  defp telegram_status(%{id: nil}, true), do: :environment
  defp telegram_status(%{id: nil}, false), do: :off
  defp telegram_status(%{enabled: true}, _env?), do: :active
  defp telegram_status(_channel, _env?), do: :disabled

  defp telegram_status_label(:active), do: "Aktiv"
  defp telegram_status_label(:environment), do: "Aktiv über Umgebung"
  defp telegram_status_label(:disabled), do: "Ausgeschaltet"
  defp telegram_status_label(:off), do: "Nicht eingerichtet"

  defp telegram_status_class(status) when status in [:active, :environment],
    do: "bg-success/15 text-success"

  defp telegram_status_class(_status), do: "bg-base-200 text-base-content/60"
end
