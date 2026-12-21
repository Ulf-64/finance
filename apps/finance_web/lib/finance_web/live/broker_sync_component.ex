defmodule FinanceWeb.BrokerSyncComponent do
  @moduledoc """
  Two-phase login and sync flow for Comdirect and Trade Republic.

  Shared by `/accounts` (`part: :accounts`, accounts and bookings) and
  `/depots` (`part: :depots`, depots and positions), so each page only syncs
  its own data. The parent renders the component while a sync is open and
  receives `{FinanceWeb.BrokerSyncComponent, :done}` after a successful import
  (to reload its data) or `{FinanceWeb.BrokerSyncComponent, :closed}` on
  cancel. Flash messages are forwarded to the parent as
  `{FinanceWeb.BrokerSyncComponent, {:flash, kind, message}}`.
  """
  use FinanceWeb, :live_component

  alias Finance.Banking
  alias Finance.Banking.BrokerLogins
  alias Finance.Depots

  @impl true
  def mount(socket) do
    {:ok, assign(socket, step: :login, session: nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> load_login()}
  end

  @impl true
  def handle_event("cancel", _params, socket) do
    send(self(), {__MODULE__, :closed})
    {:noreply, socket}
  end

  # A blank PIN field uses the cached PIN (see `Finance.Banking.BrokerLogins`).
  def handle_event("login", params, socket) do
    {login_id, pin} = credentials(socket.assigns.provider, params)

    pin =
      if blank?(pin), do: BrokerLogins.pin(socket.assigns.current_scope, key(socket)), else: pin

    if pin do
      {:noreply, login(socket, login_id, pin)}
    else
      {:noreply,
       socket |> load_login() |> notify(:error, "Bitte #{secret_name(socket)} eingeben.")}
    end
  end

  def handle_event("forget_pin", _params, socket) do
    BrokerLogins.forget_pin(socket.assigns.current_scope, key(socket))
    {:noreply, socket |> load_login() |> notify(:info, "#{secret_label(socket)} vergessen.")}
  end

  def handle_event("complete", params, %{assigns: %{provider: :comdirect}} = socket) do
    %{current_scope: scope, session: session, part: part} = socket.assigns

    case Depots.comdirect_sync(scope, session, params["tan"], part) do
      {:ok, summary} ->
        {:noreply, done(socket, summary)}

      {:error, reason} ->
        {:noreply, notify(socket, :error, "Abruf fehlgeschlagen: #{inspect(reason)}")}
    end
  end

  def handle_event("complete", params, %{assigns: %{provider: :trade_republic}} = socket) do
    %{current_scope: scope, session: session, part: part} = socket.assigns

    case Depots.trade_republic_sync(scope, session, params["code"], part) do
      {:ok, summary} ->
        {:noreply, done(socket, summary)}

      {:error, {:approval_pending, session}} ->
        {:noreply,
         socket
         |> notify(
           :info,
           "Noch nicht bestätigt. Bestätige die Anmeldung in der Trade-Republic-App und klicke erneut auf „Weiter“."
         )
         |> assign(session: session)}

      {:error, reason} ->
        {:noreply, notify(socket, :error, trade_republic_error(reason, "Abruf fehlgeschlagen"))}
    end
  end

  def handle_event("complete", params, %{assigns: %{provider: :hanseatic}} = socket) do
    %{current_scope: scope, session: session} = socket.assigns

    case Banking.hanseatic_sync(scope, session, params["code"]) do
      {:ok, summary} ->
        {:noreply, done(socket, summary)}

      {:error, {:approval_pending, session}} ->
        {:noreply,
         socket
         |> notify(
           :info,
           "Noch nicht bestätigt. Bestätige die Anmeldung in der Hanseatic-Bank-App und klicke erneut auf „Weiter“."
         )
         |> assign(session: session)}

      {:error, reason} ->
        {:noreply, notify(socket, :error, hanseatic_error(reason, "Abruf fehlgeschlagen"))}
    end
  end

  defp login(%{assigns: %{provider: :comdirect}} = socket, login_id, pin) do
    case Depots.comdirect_login(login_id, pin) do
      {:ok, session} ->
        socket |> remember(login_id, pin) |> assign(step: :await_tan, session: session)

      {:error, reason} ->
        socket
        |> login_failed()
        |> notify(:error, "Anmeldung fehlgeschlagen: #{inspect(reason)}")
    end
  end

  defp login(%{assigns: %{provider: :trade_republic}} = socket, login_id, pin) do
    case Depots.trade_republic_login(login_id, pin) do
      {:ok, session} ->
        socket |> remember(login_id, pin) |> assign(step: :await_approval, session: session)

      {:error, reason} ->
        socket
        |> login_failed()
        |> notify(:error, trade_republic_error(reason, "Anmeldung fehlgeschlagen"))
    end
  end

  defp login(%{assigns: %{provider: :hanseatic}} = socket, login_id, pin) do
    case Banking.hanseatic_login(login_id, pin) do
      {:ok, session} ->
        socket
        |> remember(login_id, pin)
        |> assign(step: hanseatic_step(session), session: session)

      {:error, reason} ->
        socket
        |> login_failed()
        |> notify(:error, hanseatic_error(reason, "Anmeldung fehlgeschlagen"))
    end
  end

  defp credentials(:comdirect, params), do: {params["zugangsnummer"], params["pin"]}
  defp credentials(:trade_republic, params), do: {params["phone"], params["pin"]}
  defp credentials(:hanseatic, params), do: {params["login_id"], params["password"]}

  defp blank?(value), do: is_nil(value) or String.trim(value) == ""

  defp key(socket), do: Atom.to_string(socket.assigns.provider)

  defp secret_label(%{assigns: %{provider: :hanseatic}}), do: "Passwort"
  defp secret_label(_socket), do: "PIN"

  defp secret_name(%{assigns: %{provider: :hanseatic}}), do: "das Passwort"
  defp secret_name(_socket), do: "die PIN"

  # The login id and the cached-PIN flag prefill the login form.
  defp load_login(socket) do
    %{current_scope: scope} = socket.assigns

    assign(socket,
      login_id: BrokerLogins.login_id(scope, key(socket)),
      pin_cached: BrokerLogins.pin_cached?(scope, key(socket))
    )
  end

  # Only an accepted login is remembered, as with FinTS.
  defp remember(socket, login_id, pin) do
    BrokerLogins.remember(socket.assigns.current_scope, key(socket), login_id, pin)
    load_login(socket)
  end

  # Resending a wrong cached PIN risks a lock, so it is forgotten on any
  # failed login.
  defp login_failed(socket) do
    BrokerLogins.forget_pin(socket.assigns.current_scope, key(socket))
    socket |> load_login() |> assign(step: :login, session: nil)
  end

  defp done(socket, summary) do
    send(self(), {__MODULE__, :done})
    notify(socket, :info, sync_message(socket.assigns.part, summary))
  end

  # LiveComponents cannot set the parent's flash themselves, so the parent
  # handles this message and shows it with its own flash group.
  defp notify(socket, kind, message) do
    send(self(), {__MODULE__, {:flash, kind, message}})
    socket
  end

  defp sync_message(:accounts, summary) do
    new_bookings = summary.inserted + summary.adopted

    "#{summary.accounts} #{ngettext("Konto", "Konten", summary.accounts)}, " <>
      "#{new_bookings} neue #{ngettext("Buchung", "Buchungen", new_bookings)} übernommen."
  end

  defp sync_message(:depots, summary) do
    "#{summary.positions} #{ngettext("Position", "Positionen", summary.positions)} " <>
      "aus #{summary.depots} #{ngettext("Depot", "Depots", summary.depots)} übernommen."
  end

  defp title(:comdirect, :depots), do: "Comdirect: Depots synchronisieren"
  defp title(:trade_republic, :accounts), do: "Trade Republic: Konto synchronisieren"
  defp title(:trade_republic, :depots), do: "Trade Republic: Depot synchronisieren"
  defp title(:hanseatic, :accounts), do: "Hanseatic Bank: Konten synchronisieren"

  defp trade_republic_error({:trade_republic, stage, reason}, prefix),
    do: "#{prefix}#{trade_republic_stage(stage)}: #{trade_republic_error_text(reason)}"

  defp trade_republic_error({:trade_republic, reason}, prefix),
    do: "#{prefix}: #{trade_republic_error_text(reason)}"

  defp trade_republic_error(reason, prefix), do: "#{prefix}: #{inspect(reason)}"

  defp trade_republic_stage(:login), do: ""
  defp trade_republic_stage(:authenticator), do: ""
  defp trade_republic_stage(:request), do: " (Datenabruf)"
  defp trade_republic_stage(:http), do: " (Verbindung)"
  defp trade_republic_stage(:websocket_connect), do: " (WebSocket-Verbindung)"
  defp trade_republic_stage(:websocket_upgrade), do: " (WebSocket-Verbindung)"
  defp trade_republic_stage(:websocket), do: " (WebSocket)"
  defp trade_republic_stage(:subscription), do: " (Datenabruf)"
  defp trade_republic_stage(:subscription_timeout), do: " (Datenabruf)"
  defp trade_republic_stage(:subscription_closed), do: " (Datenabruf)"
  defp trade_republic_stage(stage), do: " (#{stage})"

  defp trade_republic_error_text(:invalid_phone_number),
    do: "Telefonnummer ungültig. Bitte mit oder ohne Ländervorwahl eingeben."

  defp trade_republic_error_text(:invalid_credentials), do: "Telefonnummer oder PIN ist falsch."

  defp trade_republic_error_text(:rate_limited),
    do: "Zu viele Versuche. Bitte später erneut versuchen."

  defp trade_republic_error_text(:client_version_outdated),
    do: "Trade Republic hat die Version der Web-App abgelehnt."

  defp trade_republic_error_text(:process_gone),
    do: "Die Anmeldung ist abgelaufen. Bitte neu starten."

  defp trade_republic_error_text(:already_processed),
    do: "Die Anmeldung wurde bereits verwendet. Bitte neu starten."

  defp trade_republic_error_text(:invalid_authenticator_code),
    do: "Der Bestätigungscode ist falsch."

  defp trade_republic_error_text(:authenticator_code_used),
    do: "Der Bestätigungscode wurde bereits verwendet."

  defp trade_republic_error_text(:code_required),
    do: "Dieses Konto verlangt einen Code aus der Authenticator-App."

  defp trade_republic_error_text(:authentication_error),
    do: "Trade Republic hat die Web-Sitzung nicht akzeptiert. Bitte die Anmeldung neu starten."

  defp trade_republic_error_text(:session_expired),
    do: "Die Sitzung ist abgelaufen. Bitte die Anmeldung neu starten."

  defp trade_republic_error_text(status) when status in [401, 403],
    do: "Trade Republic hat die Web-Sitzung nicht akzeptiert (#{status}). Bitte neu anmelden."

  defp trade_republic_error_text(:timeout),
    do: "Zeitüberschreitung. Bitte erneut versuchen."

  defp trade_republic_error_text(:websocket_timeout),
    do: "Zeitüberschreitung beim Datenabruf (WebSocket). Bitte erneut versuchen."

  defp trade_republic_error_text(:websocket_closed),
    do: "Trade Republic hat die WebSocket-Verbindung geschlossen."

  defp trade_republic_error_text(:websocket_closed_during_handshake),
    do: "Trade Republic hat die WebSocket-Verbindung während der Anmeldung geschlossen."

  defp trade_republic_error_text(types) when is_list(types),
    do: "keine Antwort für #{Enum.join(types, ", ")}."

  defp trade_republic_error_text(reason), do: inspect(reason)

  defp hanseatic_step(%{sca_type: type}) when type in ["sms", "email"], do: :await_code
  defp hanseatic_step(_session), do: :await_approval

  defp hanseatic_error({:hanseatic, :token, :invalid_credentials}, prefix),
    do: "#{prefix}: Benutzername oder Passwort ist falsch."

  defp hanseatic_error({:hanseatic, :token, :account_locked}, prefix),
    do: "#{prefix}: Der Zugang ist gesperrt. Bitte in der Hanseatic-Bank-App entsperren."

  defp hanseatic_error({:hanseatic, :token, :invalid_code}, prefix),
    do: "#{prefix}: Der Bestätigungscode ist falsch."

  defp hanseatic_error({:hanseatic, :sca, :code_required}, prefix),
    do: "#{prefix}: Bitte den Bestätigungscode eingeben."

  defp hanseatic_error({:hanseatic, :sca, :canceled}, prefix),
    do: "#{prefix}: Die Freigabe wurde abgebrochen."

  defp hanseatic_error({:hanseatic, :sca, :failed}, prefix),
    do: "#{prefix}: Die Freigabe ist fehlgeschlagen."

  defp hanseatic_error({:hanseatic, :sca, :timeout}, prefix),
    do: "#{prefix}: Die Freigabe ist abgelaufen. Bitte neu anmelden."

  defp hanseatic_error({:hanseatic, :sca, :locked}, prefix),
    do: "#{prefix}: Der Zugang ist gesperrt."

  defp hanseatic_error({:hanseatic, :http, _reason}, prefix),
    do: "#{prefix}: Die Hanseatic Bank ist nicht erreichbar."

  defp hanseatic_error({:hanseatic, :customer_data, {:no_accounts, []}}, prefix),
    do: "#{prefix}: Die Hanseatic Bank hat keine Konten geliefert."

  defp hanseatic_error({:hanseatic, :customer_data, {:no_accounts, lists}}, prefix),
    do:
      "#{prefix}: In der Antwort der Hanseatic Bank wurde kein Konto erkannt " <>
        "(geliefert: #{Enum.join(lists, ", ")})."

  defp hanseatic_error(reason, prefix), do: "#{prefix}: #{inspect(reason)}"

  @impl true
  def render(%{provider: :hanseatic} = assigns) do
    ~H"""
    <div id="hanseatic-flow" class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
      <h2 class="mb-3 text-sm font-medium">{title(@provider, @part)}</h2>

      <.form
        :if={@step == :login}
        for={%{}}
        as={:hb}
        id="hanseatic-form"
        phx-submit="login"
        phx-target={@myself}
        class="space-y-3"
      >
        <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <div>
            <label class="text-xs text-base-content/70">Benutzername (10-stellig)</label>
            <input
              type="text"
              name="login_id"
              value={@login_id}
              inputmode="numeric"
              autocomplete="username"
              required
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums tracking-widest"
            />
          </div>
          <div>
            <label class="text-xs text-base-content/70">Passwort</label>
            <input
              type="password"
              name="password"
              autocomplete="current-password"
              required={not @pin_cached}
              placeholder={if @pin_cached, do: "gespeichert"}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
        </div>
        <p class="text-xs text-base-content/50">
          Der Benutzername wird gespeichert, das Passwort bis zu 24 Stunden nur im Arbeitsspeicher.
          Die Hanseatic Bank bestätigt den Login über die Secure App, per SMS oder E-Mail-Code.
        </p>
        <p class="text-xs text-warning">
          <.icon name="hero-exclamation-triangle-mini" class="size-4 align-text-bottom" />
          Inoffizielle Schnittstelle: Nutzung auf eigenes Risiko. Die Bank kann den Zugang
          jederzeit ändern; der Abruf läuft deshalb nur manuell.
        </p>
        <div class="flex gap-2">
          <button
            type="submit"
            id="hanseatic-login-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Anmelden
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
          <button
            :if={@pin_cached}
            type="button"
            id="hanseatic-forget-pin"
            phx-click="forget_pin"
            phx-target={@myself}
            title="Passwort aus dem Arbeitsspeicher löschen"
            class="ml-auto rounded-md px-3 py-1.5 text-sm text-base-content/70 hover:bg-base-200"
          >
            Passwort vergessen
          </button>
        </div>
      </.form>

      <.form
        :if={@step == :await_code}
        for={%{}}
        as={:hb}
        id="hanseatic-code-form"
        phx-submit="complete"
        phx-target={@myself}
        class="space-y-3"
      >
        <p class="text-sm">
          <.icon name="hero-envelope-mini" class="size-4 align-text-bottom text-primary" />
          Die Hanseatic Bank hat einen Bestätigungscode per SMS bzw. E-Mail geschickt.
        </p>
        <div>
          <label class="text-xs text-base-content/70">Bestätigungscode</label>
          <input
            type="text"
            name="code"
            inputmode="numeric"
            autocomplete="one-time-code"
            required
            class="mt-1 block w-40 rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums tracking-widest"
          />
        </div>
        <div class="flex gap-2">
          <button
            type="submit"
            id="hanseatic-complete-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Weiter
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
        </div>
      </.form>

      <.form
        :if={@step == :await_approval}
        for={%{}}
        as={:hb}
        id="hanseatic-approval-form"
        phx-submit="complete"
        phx-target={@myself}
        class="space-y-3"
      >
        <p class="text-sm">
          <.icon name="hero-device-phone-mobile-mini" class="size-4 align-text-bottom text-primary" />
          Bestätige die Anmeldung jetzt in der Hanseatic-Bank-App. Danach auf „Weiter“ klicken.
        </p>
        <div>
          <label class="text-xs text-base-content/70">
            Code (falls die App keinen Push anbietet)
          </label>
          <input
            type="text"
            name="code"
            inputmode="numeric"
            autocomplete="one-time-code"
            class="mt-1 block w-40 rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums tracking-widest"
          />
        </div>
        <div class="flex gap-2">
          <button
            type="submit"
            id="hanseatic-approval-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Weiter
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
        </div>
      </.form>
    </div>
    """
  end

  @impl true
  def render(%{provider: :trade_republic} = assigns) do
    ~H"""
    <div id="trade-republic-flow" class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
      <h2 class="mb-3 text-sm font-medium">{title(@provider, @part)}</h2>

      <.form
        :if={@step == :login}
        for={%{}}
        as={:tr}
        id="trade-republic-form"
        phx-submit="login"
        phx-target={@myself}
        class="space-y-3"
      >
        <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <div>
            <label class="text-xs text-base-content/70">Telefonnummer</label>
            <input
              type="tel"
              name="phone"
              value={@login_id}
              placeholder="0170 1234567 oder +49 170 1234567"
              autocomplete="username"
              required
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
          <div>
            <label class="text-xs text-base-content/70">PIN</label>
            <input
              type="password"
              name="pin"
              autocomplete="current-password"
              required={not @pin_cached}
              placeholder={if @pin_cached, do: "gespeichert"}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
        </div>
        <p class="text-xs text-base-content/50">
          Ohne Ländervorwahl wird +49 angenommen. Die Telefonnummer wird gespeichert, die PIN
          bis zu 24 Stunden nur im Arbeitsspeicher. Trade Republic bestätigt den Login per Push
          in der App; Kinderdepots werden nicht unterstützt.
        </p>
        <p class="text-xs text-warning">
          <.icon name="hero-exclamation-triangle-mini" class="size-4 align-text-bottom" />
          Inoffizielle Schnittstelle: Nutzung auf eigenes Risiko. Trade Republic kann den Zugang
          jederzeit ändern; der Abruf läuft deshalb nur manuell.
        </p>
        <div class="flex gap-2">
          <button
            type="submit"
            id="trade-republic-login-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Anmelden
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
          <button
            :if={@pin_cached}
            type="button"
            id="trade-republic-forget-pin"
            phx-click="forget_pin"
            phx-target={@myself}
            title="PIN aus dem Arbeitsspeicher löschen"
            class="ml-auto rounded-md px-3 py-1.5 text-sm text-base-content/70 hover:bg-base-200"
          >
            PIN vergessen
          </button>
        </div>
      </.form>

      <.form
        :if={@step == :await_approval}
        for={%{}}
        as={:tr}
        id="trade-republic-approval-form"
        phx-submit="complete"
        phx-target={@myself}
        class="space-y-3"
      >
        <p class="text-sm">
          <.icon name="hero-device-phone-mobile-mini" class="size-4 align-text-bottom text-primary" />
          Bestätige die Anmeldung jetzt in der Trade-Republic-App. Danach auf „Weiter“ klicken.
        </p>
        <div>
          <label class="text-xs text-base-content/70">
            Code (nur bei Konten mit Authenticator-App)
          </label>
          <input
            type="text"
            name="code"
            inputmode="numeric"
            autocomplete="one-time-code"
            class="mt-1 block w-40 rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums tracking-widest"
          />
        </div>
        <div class="flex gap-2">
          <button
            type="submit"
            id="trade-republic-complete-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Weiter
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
        </div>
      </.form>
    </div>
    """
  end

  def render(%{provider: :comdirect} = assigns) do
    ~H"""
    <div id="comdirect-flow" class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4">
      <h2 class="mb-3 text-sm font-medium">{title(@provider, @part)}</h2>

      <.form
        :if={@step == :login}
        for={%{}}
        as={:cd}
        id="comdirect-form"
        phx-submit="login"
        phx-target={@myself}
        class="space-y-3"
      >
        <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <div>
            <label class="text-xs text-base-content/70">Zugangsnummer</label>
            <input
              type="text"
              name="zugangsnummer"
              value={@login_id}
              autocomplete="off"
              required
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
          <div>
            <label class="text-xs text-base-content/70">PIN</label>
            <input
              type="password"
              name="pin"
              autocomplete="off"
              required={not @pin_cached}
              placeholder={if @pin_cached, do: "gespeichert"}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>
        </div>
        <p class="text-xs text-base-content/50">
          Die Zugangsnummer wird gespeichert, die PIN bis zu 24 Stunden nur im Arbeitsspeicher.
        </p>
        <div class="flex gap-2">
          <button
            type="submit"
            id="comdirect-login-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Anmelden
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
          <button
            :if={@pin_cached}
            type="button"
            id="comdirect-forget-pin"
            phx-click="forget_pin"
            phx-target={@myself}
            title="PIN aus dem Arbeitsspeicher löschen"
            class="ml-auto rounded-md px-3 py-1.5 text-sm text-base-content/70 hover:bg-base-200"
          >
            PIN vergessen
          </button>
        </div>
      </.form>

      <.form
        :if={@step == :await_tan}
        for={%{}}
        as={:cd}
        id="comdirect-tan-form"
        phx-submit="complete"
        phx-target={@myself}
        class="space-y-3"
      >
        <p class="text-sm">
          <.icon name="hero-device-phone-mobile-mini" class="size-4 align-text-bottom text-primary" />
          Du erhältst gleich eine SMS mit einer mobileTAN. Gib sie hier ein und klicke auf „Weiter".
        </p>
        <div>
          <label class="text-xs text-base-content/70">mobileTAN</label>
          <input
            type="text"
            name="tan"
            inputmode="numeric"
            autocomplete="one-time-code"
            required
            class="mt-1 block w-40 rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums tracking-widest"
          />
        </div>
        <div class="flex gap-2">
          <button
            type="submit"
            id="comdirect-complete-button"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 phx-submit-loading:opacity-60"
          >
            Weiter
          </button>
          <button
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </button>
        </div>
      </.form>
    </div>
    """
  end
end
