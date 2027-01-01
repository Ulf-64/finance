defmodule FinanceWeb.AccountLive do
  use FinanceWeb, :live_view

  alias Finance.Account
  alias Finance.AccountGroup
  alias Finance.AccountGroups
  alias Finance.Accounts
  alias Finance.Banking

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: Banking.subscribe(scope)

    syncing =
      if connected?(socket) do
        now = DateTime.utc_now()
        Map.new(Banking.syncing_connections(scope), fn {id, at} -> {id, at || now} end)
      else
        %{}
      end

    {:ok,
     socket
     |> assign(:editing, nil)
     |> assign(:form, nil)
     |> assign(:editing_group, nil)
     |> assign(:group_form, nil)
     |> assign(:broker_sync, nil)
     |> assign(:fints_syncing, false)
     |> assign(:fints_connection_id, nil)
     |> assign(:syncing, %{})
     |> assign(:sync_ticking, false)
     |> assign(:now, DateTime.utc_now())
     |> assign(:tan, nil)
     |> assign(:tan_task, nil)
     |> assign(
       :strike_available,
       Banking.strike_configured?() and
         FinanceWeb.UserAuth.maintenance_admin?(socket.assigns.current_scope.user)
     )
     |> load_accounts()
     |> load_banking()
     |> put_syncing(syncing)}
  end

  @impl true
  def handle_info({:banking_sync_started, connection_id}, socket) do
    {:noreply, put_syncing(socket, %{connection_id => DateTime.utc_now()})}
  end

  def handle_info({:banking_synced, connection_id}, socket) do
    {:noreply, socket |> update(:syncing, &Map.delete(&1, connection_id)) |> load_banking()}
  end

  # Re-renders the elapsed time of running syncs once a second.
  def handle_info(:sync_tick, socket) do
    {:noreply, socket |> assign(sync_ticking: false, now: DateTime.utc_now()) |> schedule_tick()}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, :done}, socket) do
    {:noreply, socket |> assign(:broker_sync, nil) |> load_accounts() |> load_banking()}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, {:flash, kind, message}}, socket) do
    {:noreply, put_flash(socket, kind, message)}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, :closed}, socket) do
    {:noreply, assign(socket, :broker_sync, nil)}
  end

  def handle_info({:tan_challenge, task_pid, challenge}, socket) do
    {:noreply, assign(socket, tan: challenge, tan_task: task_pid, fints_syncing: true)}
  end

  def handle_info({:fints_result, _task_pid, result}, socket) do
    socket = finish_fints_sync(socket)

    case result do
      {:ok, summary} ->
        {:noreply,
         socket
         |> put_flash(:info, fints_summary(summary))
         |> load_accounts()
         |> load_banking()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, fints_error(reason)) |> load_banking()}
    end
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # session data and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    if socket.assigns.fints_syncing do
      {:noreply,
       socket
       |> finish_fints_sync()
       |> put_flash(:error, "Der FinTS-Abruf wurde abgebrochen.")}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("assign_unassigned", %{"id" => id}, socket) do
    account = Accounts.get_account!(socket.assigns.current_scope, id)
    count = Accounts.assign_unassigned_transactions(socket.assigns.current_scope, account)

    flash_message =
      case count do
        0 ->
          "Keine ungezuordneten Buchungen vorhanden."

        n ->
          "#{n} #{ngettext("Buchung", "Buchungen", n)} dem Konto „#{account.name}\" zugeordnet."
      end

    {:noreply,
     socket
     |> put_flash(:info, flash_message)
     |> load_accounts()}
  end

  @impl true
  def handle_event("sync_now", %{"id" => id}, socket) do
    connection = Banking.get_connection!(socket.assigns.current_scope, id)

    case Banking.request_sync(socket.assigns.current_scope, connection) do
      {:ok, _job} ->
        {:noreply,
         socket
         |> put_syncing(%{connection.id => DateTime.utc_now()})
         |> put_flash(:info, "Synchronisation gestartet.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Synchronisation konnte nicht gestartet werden.")}
    end
  end

  # The Strike API key is server-wide, so only administrators may import it.
  def handle_event("sync_strike", _params, %{assigns: %{strike_available: false}} = socket) do
    {:noreply, put_flash(socket, :error, "Strike ist nicht eingerichtet.")}
  end

  def handle_event("sync_strike", _params, socket) do
    case Banking.strike_sync(socket.assigns.current_scope) do
      {:ok, summary} ->
        {:noreply,
         socket
         |> put_flash(:info, "Strike aktualisiert: #{summary.accounts} Konten.")
         |> load_accounts()
         |> load_banking()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Strike-Salden konnten nicht abgerufen werden.")}
    end
  end

  def handle_event("sync_fints", params, socket) do
    connection = Banking.get_connection!(socket.assigns.current_scope, params["id"])
    profile = connection.metadata["profile"]
    sync_opts = history_opts(params["history"])

    cond do
      socket.assigns.fints_syncing ->
        {:noreply, put_flash(socket, :error, "Es läuft bereits ein FinTS-Abruf.")}

      is_nil(profile) ->
        {:noreply, put_flash(socket, :error, "Der FinTS-Verbindung fehlt das Profil.")}

      true ->
        start_fints_sync(socket, connection.id, profile, sync_opts)
    end
  end

  def handle_event("forget_fints_pin", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    connection = Banking.get_connection!(scope, id)

    if profile = connection.metadata["profile"] do
      Banking.forget_fints_pin(scope, profile)
    end

    {:noreply, socket |> put_flash(:info, "PIN vergessen.") |> load_banking()}
  end

  def handle_event("submit-tan", %{"tan" => secret}, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:tan_response, secret})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  def handle_event("cancel-tan", _params, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:tan_response, {:error, :user_cancelled}})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  def handle_event("reconnect", %{"id" => id}, socket) do
    connection = Banking.get_connection!(socket.assigns.current_scope, id)

    case Banking.reconnect(socket.assigns.current_scope, connection) do
      {:ok, %{url: url}} ->
        {:noreply, redirect(socket, external: url)}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "Erneute Verbindung konnte nicht gestartet werden.")
         |> load_banking()}
    end
  end

  def handle_event("disconnect", %{"id" => id}, socket) do
    connection = Banking.get_connection!(socket.assigns.current_scope, id)

    case Banking.disconnect(socket.assigns.current_scope, connection) do
      {:ok, _connection} ->
        {:noreply,
         socket
         |> put_flash(:info, "Bankverbindung getrennt. Konten und Buchungen bleiben erhalten.")
         |> load_banking()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Bankverbindung konnte nicht getrennt werden.")}
    end
  end

  def handle_event("remove_connection", %{"id" => id}, socket) do
    connection = Banking.get_connection!(socket.assigns.current_scope, id)

    case Banking.remove_connection(socket.assigns.current_scope, connection) do
      {:ok, _connection} ->
        {:noreply,
         socket
         |> put_flash(:info, "Bankverbindung entfernt.")
         |> load_banking()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Bankverbindung konnte nicht entfernt werden.")}
    end
  end

  # Comdirect, Trade Republic and Hanseatic Bank have no PSD2 consent; their
  # accounts are pulled by an interactive login (new setups start in the
  # account setup wizard, syncs run from the connection card).
  def handle_event("broker_sync_start", %{"provider" => provider}, socket) do
    {:noreply, assign(socket, :broker_sync, broker_provider(provider))}
  end

  @impl true
  def handle_event("edit", %{"id" => id}, socket) do
    account = Accounts.get_account!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(editing_group: nil, group_form: nil)
     |> assign(:editing, account.id)
     |> assign(:form, to_form(Accounts.change_account(account)))}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  def handle_event("validate", %{"account" => attrs}, socket) do
    account = Accounts.get_account!(socket.assigns.current_scope, socket.assigns.editing)
    changeset = Accounts.change_account(account, attrs)

    {:noreply, assign(socket, :form, to_form(Map.put(changeset, :action, :validate)))}
  end

  def handle_event("save", %{"account" => attrs}, socket) do
    account = Accounts.get_account!(socket.assigns.current_scope, socket.assigns.editing)

    case Accounts.update_account(account, attrs) do
      {:ok, _account} ->
        {:noreply,
         socket
         |> put_flash(:info, "Konto gespeichert.")
         |> assign(editing: nil, form: nil)
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    account = Accounts.get_account!(socket.assigns.current_scope, id)

    case Accounts.delete_account(account) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Konto „#{account.name}\" entfernt.")
         |> load_accounts()
         |> load_banking()}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Konto konnte nicht entfernt werden.")}
    end
  end

  # ── Account groups ───────────────────────────────────────────────────────

  def handle_event("new_group", _params, socket) do
    {:noreply,
     socket
     |> assign(editing: nil, form: nil)
     |> assign(:editing_group, :new)
     |> assign(:group_form, to_form(AccountGroups.change(%AccountGroup{})))}
  end

  def handle_event("edit_group", %{"id" => id}, socket) do
    group = AccountGroups.get!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(editing: nil, form: nil)
     |> assign(:editing_group, group.id)
     |> assign(:group_form, to_form(AccountGroups.change(group)))}
  end

  def handle_event("cancel_group", _params, socket) do
    {:noreply, assign(socket, editing_group: nil, group_form: nil)}
  end

  # The collapse state is stored on the group, so it survives reloads.
  def handle_event("toggle_group", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    group = AccountGroups.get!(scope, id)
    {:ok, _group} = AccountGroups.update(scope, group, %{expanded: not group.expanded})

    {:noreply, load_accounts(socket)}
  end

  def handle_event("save_group", %{"account_group" => attrs}, socket) do
    scope = socket.assigns.current_scope
    attrs = Map.update(attrs, "parent_id", nil, &blank_to_nil/1)

    result =
      case socket.assigns.editing_group do
        :new -> AccountGroups.create(scope, attrs)
        id -> AccountGroups.update(scope, AccountGroups.get!(scope, id), attrs)
      end

    case result do
      {:ok, _group} ->
        {:noreply,
         socket
         |> put_flash(:info, "Gruppe gespeichert.")
         |> assign(editing_group: nil, group_form: nil)
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply, assign(socket, :group_form, to_form(changeset))}
    end
  end

  def handle_event("delete_group", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case AccountGroups.delete(scope, AccountGroups.get!(scope, id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Gruppe gelöscht. Ihr Inhalt ist eine Ebene nach oben gerückt.")
         |> load_accounts()}

      {:error, :name_conflict} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Gruppe nicht gelöscht: Eine Untergruppe heißt wie eine Gruppe auf der Ebene darüber."
         )}
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp load_accounts(socket) do
    scope = socket.assigns.current_scope
    accounts = Accounts.list_accounts(scope)

    total_balances = AccountGroups.balance_sums(accounts)

    socket
    |> assign(:accounts, accounts)
    |> assign(:merchant_icons, Finance.Merchants.list(scope))
    |> assign(
      :rows,
      AccountGroups.rows(AccountGroups.tree(scope, accounts))
    )
    |> assign(:group_options, AccountGroups.group_options(scope))
    |> assign(:total_balances, total_balances)
    |> assign(:today, Date.utc_today())
    |> assign(
      :unassigned_count,
      Accounts.count_unassigned_transactions(socket.assigns.current_scope)
    )
  end

  # Group options for the parent select: a group must not move into itself or
  # one of its subgroups.
  defp parent_options(scope, :new), do: AccountGroups.group_options(scope)
  defp parent_options(scope, id), do: AccountGroups.group_options(scope, id)

  defp indent(depth), do: "--depth: #{depth}"

  defp load_banking(socket) do
    scope = socket.assigns.current_scope
    connections = Banking.list_connections(scope)

    cached_pins =
      for %{provider: "fints", metadata: %{"profile" => profile}} <- connections,
          is_binary(profile) and Banking.fints_pin_cached?(scope, profile),
          into: MapSet.new(),
          do: profile

    socket
    |> assign(:bank_connections, connections)
    |> assign(:cached_pins, cached_pins)
  end

  defp start_fints_sync(socket, connection_id, profile, sync_opts) do
    scope = socket.assigns.current_scope
    live_view = self()

    case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
           on_challenge = fn challenge ->
             send(live_view, {:tan_challenge, self(), challenge})

             receive do
               {:tan_response, secret} when is_binary(secret) -> secret
               {:tan_response, {:error, reason}} -> {:error, reason}
             after
               300_000 -> {:error, :tan_timeout}
             end
           end

           result = Banking.sync_fints(scope, profile, [on_challenge: on_challenge] ++ sync_opts)
           send(live_view, {:fints_result, self(), result})
         end) do
      {:ok, pid} ->
        Process.monitor(pid)

        {:noreply,
         socket
         |> assign(
           fints_syncing: true,
           fints_connection_id: connection_id,
           tan: nil,
           tan_task: nil
         )
         |> put_syncing(%{connection_id => DateTime.utc_now()})}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "FinTS-Prozess konnte nicht gestartet werden: #{inspect(reason)}"
         )}
    end
  end

  defp finish_fints_sync(socket) do
    socket
    |> update(:syncing, &Map.delete(&1, socket.assigns.fints_connection_id))
    |> assign(tan: nil, tan_task: nil, fints_syncing: false, fints_connection_id: nil)
  end

  # Keeps an already known start time, so the elapsed time does not reset
  # when the job announces itself after a click.
  defp put_syncing(socket, started) do
    socket
    |> update(:syncing, &Map.merge(started, &1))
    |> assign(:now, DateTime.utc_now())
    |> schedule_tick()
  end

  defp schedule_tick(%{assigns: %{sync_ticking: false, syncing: syncing}} = socket)
       when map_size(syncing) > 0 do
    Process.send_after(self(), :sync_tick, 1000)
    assign(socket, :sync_ticking, true)
  end

  defp schedule_tick(socket), do: socket

  defp history_opts(nil), do: []

  defp history_opts(days) when is_binary(days) do
    case Integer.parse(days) do
      {days, ""} when days > 0 -> [history: days]
      _other -> []
    end
  end

  defp history_opts(_other), do: []

  defp fints_summary(summary) do
    bookings = summary.inserted + summary.adopted

    "#{summary.accounts} #{ngettext("Konto", "Konten", summary.accounts)}, " <>
      "#{bookings} neue #{ngettext("Buchung", "Buchungen", bookings)} übernommen."
  end

  defp fints_error(:missing_product_id),
    do: "FINTS_PRODUCT_ID ist nicht gesetzt."

  defp fints_error(:missing_state),
    do: "Für diese FinTS-Verbindung fehlt der gespeicherte Zustand. Bitte neu einrichten."

  defp fints_error({:not_cleared, account}) do
    "Die Bank hat für Konto #{account} weder HKCAZ (camt) noch HKKAZ (MT940) freigegeben. " <>
      "Laut UPD darf dieses Konto keine Umsätze abrufen."
  end

  defp fints_error(:too_many_transaction_pages),
    do: "Die Bank hat zu viele Umsatz-Seiten geliefert. Bitte den Zeitraum eingrenzen."

  defp fints_error(:missing_hicaz) do
    "Die Bank hat keine camt-Umsätze geliefert. Prüfe IBAN/BIC des Kontos und ob HKCAZ freigeschaltet ist."
  end

  defp fints_error(:missing_hikaz),
    do: "Die Bank hat keine MT940-Umsätze geliefert, obwohl HKKAZ freigegeben ist."

  defp fints_error(:unknown_profile), do: "FinTS-Profil nicht gefunden."

  defp fints_error(:pin_required), do: "PIN erforderlich."

  defp fints_error(:insecure_endpoint),
    do: "Die FinTS-URL muss mit https:// beginnen. Bitte das Profil neu einrichten."

  defp fints_error(:timeout), do: "Zeitüberschreitung beim FinTS-Abruf."

  defp fints_error({:challenge_failed, :user_cancelled}), do: "Freigabe abgebrochen."

  defp fints_error({:challenge_failed, :tan_timeout}),
    do: "Zeitüberschreitung bei der Freigabe."

  defp fints_error({:challenge_failed, reason}),
    do: "Freigabe fehlgeschlagen: #{inspect(reason)}"

  defp fints_error({:exit_status, _status, tail}) when is_list(tail) do
    cond do
      Enum.any?(
        tail,
        &(String.contains?(&1, "9078") or String.contains?(&1, "nicht registriert"))
      ) ->
        "Die Bank kennt die FinTS-Produktregistrierung nicht (HBCI 9078)."

      Enum.any?(tail, &String.contains?(&1, "profile has no accounts")) ->
        "Das FinTS-Profil ist nicht vollständig eingerichtet: Es enthält keine Konten. " <>
          "Bitte die FinTS-Einrichtung unter „Bank verbinden“ erneut ausführen."

      true ->
        reversed = Enum.reverse(tail)

        detail =
          Enum.find(reversed, &String.contains?(&1, "HBCI:")) ||
            Enum.find(reversed, &String.starts_with?(&1, "ERROR")) ||
            Enum.find(reversed, &(&1 != ""))

        "FinTS-Abruf fehlgeschlagen: #{detail || "unbekannter Fehler"}"
    end
  end

  defp fints_error(reason), do: "FinTS-Abruf fehlgeschlagen: #{inspect(reason)}"

  defp challenge_text(nil), do: nil

  defp challenge_text(text) when is_binary(text) do
    text
    |> String.split("<html>")
    |> hd()
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp decoupled_tan?(tan) do
    tan["zka_tan_name"] == "Decoupled" or
      String.contains?(to_string(tan["method_name"]), "App") or
      String.contains?(to_string(tan["text"]), "App")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Konten
        <:subtitle>Eigene Bankkonten anlegen und verwalten</:subtitle>
        <:actions>
          <button
            type="button"
            id="new-account-group"
            phx-click="new_group"
            class={pill_class()}
          >
            <.icon name="hero-folder-plus-mini" class="size-4" /> Gruppe
          </button>
          <button
            :if={@strike_available and not Enum.any?(@bank_connections, &(&1.provider == "strike"))}
            type="button"
            id="sync-strike"
            phx-click="sync_strike"
            class={pill_class()}
          >
            <.icon name="hero-bolt-mini" class="size-4" /> Strike verbinden
          </button>
          <.link
            navigate={~p"/accounts/connect"}
            id="open-connect-wizard"
            class={primary_pill_class()}
          >
            <.icon name="hero-plus-mini" class="size-4" /> Bank verbinden
          </.link>
        </:actions>
      </.header>

      <section :if={@accounts != []} id="accounts-total-row" class="px-1 pb-2">
        <p class="text-xs font-medium text-muted">
          Summe aktueller Salden <span class="font-normal">· per {format_date(@today)}</span>
        </p>
        <%!-- balance_sums puts EUR first; other currencies follow in small type --%>
        <p class={[
          "mt-1 text-4xl font-semibold tracking-tight tabular-nums sm:text-5xl",
          balance_class(@total_balances)
        ]}>
          {Format.sums(Enum.take(@total_balances, 1))}
        </p>
        <p
          :if={length(@total_balances) > 1}
          id="accounts-total-other"
          class="mt-1 text-sm tabular-nums text-muted"
        >
          {Format.sums(Enum.drop(@total_balances, 1))}
        </p>
      </section>

      <div
        :if={@editing_group != nil}
        id="account-group-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          {if @editing_group == :new, do: "Neue Gruppe", else: "Gruppe bearbeiten"}
        </h2>

        <.form
          for={@group_form}
          id="account-group-form-element"
          phx-submit="save_group"
          class="space-y-3"
        >
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
              <input
                type="text"
                name={@group_form[:name].name}
                value={Phoenix.HTML.Form.normalize_value("text", @group_form[:name].value)}
                required
                placeholder="z.B. Privat"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
              <p
                :for={msg <- Enum.map(@group_form[:name].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">Übergeordnete Gruppe</label>
              <select
                name={@group_form[:parent_id].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— oberste Ebene —</option>
                <option
                  :for={{label, id} <- parent_options(@current_scope, @editing_group)}
                  value={id}
                  selected={to_string(id) == to_string(@group_form[:parent_id].value)}
                >
                  {label}
                </option>
              </select>
              <p
                :for={msg <- Enum.map(@group_form[:parent_id].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div>
              <label class="text-xs text-base-content/70">
                Icon <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@group_form[:icon].name}
                value={Phoenix.HTML.Form.normalize_value("text", @group_form[:icon].value)}
                placeholder="hero-folder"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Sortierung <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="number"
                min="0"
                name={@group_form[:sort].name}
                value={Phoenix.HTML.Form.normalize_value("number", @group_form[:sort].value)}
                placeholder="0"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Perspektive <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@group_form[:perspective].name}
                value={Phoenix.HTML.Form.normalize_value("text", @group_form[:perspective].value)}
                placeholder="z.B. Privat"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <div class="flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              phx-click="cancel_group"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div
        :if={@editing != nil}
        id="account-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">
          Konto bearbeiten
        </h2>

        <.form
          for={@form}
          id="account-form-element"
          phx-change="validate"
          phx-submit="save"
          class="space-y-3"
        >
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
              <input
                type="text"
                name={@form[:name].name}
                value={Phoenix.HTML.Form.normalize_value("text", @form[:name].value)}
                required
                placeholder="z.B. DKB Girokonto"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
              <p
                :for={msg <- Enum.map(@form[:name].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>

            <div>
              <label class="text-xs text-base-content/70">Kontotyp</label>
              <select
                name={@form[:type].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— keine Angabe —</option>
                <option
                  :for={type <- type_options(@form[:type].value)}
                  value={type}
                  selected={to_string(type) == to_string(@form[:type].value)}
                >
                  {type}
                </option>
              </select>
              <p
                :for={msg <- Enum.map(@form[:type].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label class="text-xs text-base-content/70">
              IBAN <span class="text-base-content/40">— optional, z.B. für Bargeld-Konten</span>
            </label>
            <input
              type="text"
              name={@form[:iban].name}
              value={Phoenix.HTML.Form.normalize_value("text", @form[:iban].value)}
              placeholder="DE89 3704 0044 0532 0130 00"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-mono"
            />
            <p
              :for={msg <- Enum.map(@form[:iban].errors, &translate_error/1)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">
                Inhaber <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@form[:owner].name}
                value={Phoenix.HTML.Form.normalize_value("text", @form[:owner].value)}
                placeholder="z.B. Max Mustermann"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Dispo (€) <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="number"
                step="0.01"
                min="0"
                name={@form[:overdraft_limit].name}
                value={Phoenix.HTML.Form.normalize_value("number", @form[:overdraft_limit].value)}
                placeholder="0.00"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
              <p
                :for={msg <- Enum.map(@form[:overdraft_limit].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
          </div>

          <div>
            <label class="text-xs text-base-content/70">Gruppe</label>
            <select
              name={@form[:account_group_id].name}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            >
              <option value="">— keine Gruppe —</option>
              <option
                :for={{label, id} <- @group_options}
                value={id}
                selected={to_string(id) == to_string(@form[:account_group_id].value)}
              >
                {label}
              </option>
            </select>
            <p
              :for={msg <- Enum.map(@form[:account_group_id].errors, &translate_error/1)}
              class="mt-1 text-xs text-error"
            >
              {msg}
            </p>
          </div>

          <div>
            <label class="text-xs text-base-content/70">
              Bank / Institut <span class="text-base-content/40">— optional</span>
            </label>
            <input
              type="text"
              name={@form[:bank].name}
              value={Phoenix.HTML.Form.normalize_value("text", @form[:bank].value)}
              placeholder="z.B. DKB AG"
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>

          <div class="grid grid-cols-2 gap-3">
            <div>
              <label class="text-xs text-base-content/70">
                Saldo (€) <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="number"
                step="0.01"
                name={@form[:balance].name}
                value={Phoenix.HTML.Form.normalize_value("number", @form[:balance].value)}
                placeholder="0.00"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Stichtag <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="date"
                name={@form[:balance_date].name}
                value={Phoenix.HTML.Form.normalize_value("date", @form[:balance_date].value)}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>
          <p class="-mt-1 text-xs text-base-content/50">
            Saldo zum Stichtag. Nur Buchungen nach dem Stichtag werden auf den Saldo aufgerechnet — so bringst du den Kontostand jederzeit manuell auf den neuesten Stand. Ohne Stichtag zählen alle Buchungen.
          </p>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div>
              <label class="text-xs text-base-content/70">
                Icon <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@form[:icon].name}
                value={Phoenix.HTML.Form.normalize_value("text", @form[:icon].value)}
                placeholder="hero-banknotes"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Sortierung <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="number"
                min="0"
                name={@form[:sort].name}
                value={Phoenix.HTML.Form.normalize_value("number", @form[:sort].value)}
                placeholder="0"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm tabular-nums"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Perspektive <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@form[:perspective].name}
                value={Phoenix.HTML.Form.normalize_value("text", @form[:perspective].value)}
                placeholder="z.B. Privat"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <label class="inline-flex items-center gap-2 text-sm">
            <input type="hidden" name={@form[:closed].name} value="false" />
            <input
              type="checkbox"
              name={@form[:closed].name}
              value="true"
              checked={@form[:closed].value in [true, "true"]}
              class="size-4 rounded border-base-300"
            /> Konto geschlossen (zählt nicht mehr zum Gesamtvermögen)
          </label>

          <div class="flex gap-2">
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Speichern
            </button>
            <button
              type="button"
              phx-click="cancel"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div
        :if={@unassigned_count > 0 and @accounts != []}
        id="unassigned-hint"
        class="flex items-start gap-3 rounded-2xl bg-[var(--bg-elevated)] px-4 py-3 text-[13px] text-strong shadow-[var(--card-shadow)]"
      >
        <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-warning/15 text-warning">
          <.icon name="hero-inbox-arrow-down" class="size-4" />
        </span>
        <span>
          {@unassigned_count} {ngettext("Buchung ist", "Buchungen sind", @unassigned_count)} noch keinem Konto zugeordnet.
          <span class="text-muted">
            Über „Buchungen zuordnen“ an einem Konto übergibst du alle ungezuordneten Buchungen pauschal diesem Konto.
          </span>
        </span>
      </div>

      <section id="accounts-list" class="surface-panel p-2">
        <p :if={@accounts == []} class="px-4 py-10 text-center text-[13px] text-muted">
          Noch keine Konten angelegt. Über „Bank verbinden“ richtest du ein Konto ein;
          ein Offline-Konto lässt sich dort ebenfalls anlegen.
        </p>
        <%= for row <- @rows do %>
          <div
            :if={row.kind == :group}
            id={"account-group-row-#{row.group.id}"}
            data-depth={row.depth}
            tabindex="0"
            class="group/row tree-indent flex flex-wrap items-center gap-x-3 gap-y-2 rounded-xl py-2 pr-3 outline-none transition-colors hover:bg-[var(--bg-base)] focus-within:bg-[var(--bg-base)] md:flex-nowrap"
            style={indent(row.depth)}
          >
            <button
              type="button"
              id={"toggle-group-#{row.group.id}"}
              phx-click="toggle_group"
              phx-value-id={row.group.id}
              aria-expanded={to_string(not row.collapsed)}
              title={if row.collapsed, do: "Gruppe aufklappen", else: "Gruppe zuklappen"}
              class="flex min-w-0 flex-1 cursor-pointer items-center gap-2 text-left text-[13px] font-semibold text-strong"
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
              <.icon
                name={icon_name(row.group.icon, "hero-folder-mini")}
                class="size-4 shrink-0 text-muted"
              />
              <span class="truncate">{row.group.name}</span>
            </button>
            <div class={row_actions_class()}>
              <button
                type="button"
                phx-click="edit_group"
                phx-value-id={row.group.id}
                class={small_pill_class()}
              >
                Bearbeiten
              </button>
              <button
                type="button"
                phx-click="delete_group"
                phx-value-id={row.group.id}
                data-confirm={"Gruppe „#{row.group.name}“ löschen? Untergruppen und Konten rücken eine Ebene nach oben."}
                class={danger_pill_class()}
              >
                Löschen
              </button>
            </div>
            <span
              class={[
                "shrink-0 text-right text-[13px] font-semibold tabular-nums md:w-36",
                balance_class(row.totals)
              ]}
              title="Summe der aktuellen Salden in dieser Gruppe"
            >
              {Format.sums(row.totals)}
            </span>
          </div>
          <.account_row
            :if={row.kind == :account}
            a={row.account}
            depth={row.depth}
            unassigned_count={@unassigned_count}
            icons={@merchant_icons}
          />
        <% end %>
      </section>

      <section id="banking" class="space-y-3 pt-4">
        <div class="px-1">
          <h2 class="text-[15px] font-semibold tracking-tight text-strong">Bankverbindungen</h2>
          <p class="text-xs text-muted">
            Konten und Umsätze automatisch abrufen — per FinTS oder Direktanbindung. Zugangsdaten werden nicht gespeichert.
          </p>
        </div>

        <.live_component
          :if={@broker_sync}
          module={FinanceWeb.BrokerSyncComponent}
          id={"broker-sync-#{@broker_sync}"}
          provider={@broker_sync}
          part={:accounts}
          current_scope={@current_scope}
        />

        <div
          :if={@bank_connections == []}
          id="bank-connections-empty"
          class="rounded-[1.125rem] border border-dashed border-[var(--border-strong)] px-5 py-4 text-[13px] text-muted"
        >
          Noch keine Bank verbunden. Über
          <.link
            navigate={~p"/accounts/connect"}
            class="font-medium text-[var(--accent)] hover:underline"
          >
            „Bank verbinden“
          </.link>
          holst du Konten und Umsätze automatisch ab.
        </div>

        <div :if={@bank_connections != []} id="bank-connections" class="grid gap-3 lg:grid-cols-2">
          <div
            :for={connection <- @bank_connections}
            id={"bank-connection-#{connection.id}"}
            class="surface-panel flex flex-col gap-4 p-5"
          >
            <div class="flex items-start gap-3">
              <FinanceWeb.MerchantIcon.bank_tile
                name={connection.aspsp_name || "Bank"}
                icons={@merchant_icons}
              />
              <div class="min-w-0 flex-1">
                <div class="flex flex-wrap items-center gap-2">
                  <h3 class="text-[13.5px] font-semibold text-strong">
                    {connection.aspsp_name || "Bank"}
                  </h3>
                  <span
                    :if={connection.provider == "fints"}
                    class="rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] font-medium text-muted"
                  >
                    FinTS
                  </span>
                  <span class="inline-flex items-center gap-1.5 text-xs text-muted">
                    <span class={["size-2 rounded-full", status_class(connection.status)]} />
                    {status_label(connection.status)}
                  </span>
                </div>
                <p class="mt-1 text-xs text-muted">
                  {length(connection.accounts)}
                  {ngettext("Konto", "Konten", length(connection.accounts))}
                  <span :if={connection.consent_valid_until}>
                    · Einwilligung bis {format_date(connection.consent_valid_until)}
                  </span>
                  <span :if={consent_expiring?(connection)} class="font-medium text-warning">
                    · läuft bald ab
                  </span>
                  <span :if={connection.last_synced_at}>
                    · Zuletzt synchronisiert {format_datetime(connection.last_synced_at)}
                  </span>
                </p>
                <p :if={connection.provider == "fints"} class="mt-1 text-xs text-muted">
                  Gelesen über den nativen FinTS-Client. Aktualisierung über
                  „Jetzt synchronisieren“ oder den geplanten Sync.
                </p>
                <p :if={connection.provider == "comdirect_rest"} class="mt-1 text-xs text-muted">
                  Diese Verbindung wird nicht mehr für Konten und Buchungen aktualisiert.
                  Richte comdirect über FinTS neu ein; Depots werden unter
                  <.link
                    navigate={~p"/depots"}
                    class="font-medium text-[var(--accent)] hover:underline"
                  >
                    Depots
                  </.link>
                  synchronisiert.
                </p>
                <p :if={connection.provider == "trade_republic"} class="mt-1 text-xs text-muted">
                  Gelesen über die Trade-Republic-Web-App. „Jetzt synchronisieren“ holt das
                  Verrechnungskonto mit Buchungen; das Depot wird unter
                  <.link
                    navigate={~p"/depots"}
                    class="font-medium text-[var(--accent)] hover:underline"
                  >
                    Depots
                  </.link>
                  synchronisiert.
                </p>
                <p :if={connection.provider == "strike"} class="mt-1 text-xs text-muted">
                  Salden über die Strike-API, stündlich aktualisiert. Das BTC-Guthaben wird
                  zum aktuellen Strike-Kurs in Euro umgerechnet; Buchungen werden nicht
                  abgerufen.
                </p>
                <p :if={connection.provider == "hanseatic"} class="mt-1 text-xs text-muted">
                  Gelesen über die Hanseatic-Bank-Web-App. „Jetzt synchronisieren“ holt Konten,
                  Salden und Buchungen. Überweisungen werden nicht unterstützt.
                </p>
                <p :if={connection.last_error} class="mt-1 text-xs text-[var(--negative)]">
                  {connection.last_error}
                </p>
              </div>
            </div>

            <div class="flex flex-wrap gap-2">
              <button
                :if={connection.provider in ["trade_republic", "hanseatic"]}
                type="button"
                id={"broker-sync-now-#{connection.id}"}
                phx-click="broker_sync_start"
                phx-value-provider={broker_provider_param(connection.provider)}
                class={accent_pill_class()}
              >
                <.icon name="hero-arrow-path-mini" class="size-3.5" /> Jetzt synchronisieren
              </button>
              <button
                :if={connection.provider == "strike" and @strike_available}
                type="button"
                id={"strike-sync-now-#{connection.id}"}
                phx-click="sync_strike"
                class={accent_pill_class()}
              >
                <.icon
                  name="hero-arrow-path-mini"
                  class="size-3.5 phx-click-loading:motion-safe:animate-spin"
                /> Jetzt synchronisieren
              </button>
              <button
                :if={
                  connection.provider == "fints" and connection.status == "active" and
                    not is_nil(connection.metadata["profile"])
                }
                type="button"
                id={"sync-fints-#{connection.id}"}
                phx-click="sync_fints"
                phx-value-id={connection.id}
                disabled={@fints_syncing}
                class={accent_pill_class()}
              >
                <.sync_label started_at={@syncing[connection.id]} now={@now} />
              </button>
              <button
                :if={
                  connection.provider == "fints" and connection.status == "active" and
                    not is_nil(connection.metadata["profile"])
                }
                type="button"
                id={"sync-fints-history-#{connection.id}"}
                phx-click="sync_fints"
                phx-value-id={connection.id}
                phx-value-history="360"
                disabled={@fints_syncing}
                title="Lädt bis zu 360 Tage rückwirkend; die Bank begrenzt den Zeitraum. Kann eine TAN auslösen."
                class={small_pill_class()}
              >
                Historie (360 Tage)
              </button>
              <button
                :if={
                  connection.provider == "fints" and
                    MapSet.member?(@cached_pins, connection.metadata["profile"])
                }
                type="button"
                id={"forget-pin-#{connection.id}"}
                phx-click="forget_fints_pin"
                phx-value-id={connection.id}
                disabled={@fints_syncing}
                title="Die PIN ist bis zu 24 Stunden im Arbeitsspeicher gespeichert."
                class={small_pill_class()}
              >
                PIN vergessen
              </button>
              <button
                :if={
                  connection.status == "active" and
                    connection.provider not in [
                      "fints",
                      "comdirect_rest",
                      "trade_republic",
                      "hanseatic",
                      "strike"
                    ]
                }
                type="button"
                id={"sync-now-#{connection.id}"}
                phx-click="sync_now"
                phx-value-id={connection.id}
                disabled={Map.has_key?(@syncing, connection.id)}
                class={accent_pill_class()}
              >
                <.sync_label started_at={@syncing[connection.id]} now={@now} />
              </button>
              <button
                :if={
                  connection.provider not in [
                    "fints",
                    "comdirect_rest",
                    "trade_republic",
                    "hanseatic",
                    "strike"
                  ] and
                    (connection.status in ["expired", "denied", "revoked", "error"] or
                       (connection.status == "active" and consent_expiring?(connection)))
                }
                type="button"
                id={"reconnect-#{connection.id}"}
                phx-click="reconnect"
                phx-value-id={connection.id}
                class={small_pill_class()}
              >
                Erneut verbinden
              </button>
              <button
                type="button"
                id={"disconnect-#{connection.id}"}
                phx-click="disconnect"
                phx-value-id={connection.id}
                data-confirm="Bankverbindung trennen? Konten und Buchungen bleiben erhalten."
                class={[danger_pill_class(), "ml-auto"]}
              >
                Trennen
              </button>
              <button
                :if={connection.status != "active" and connection.accounts == []}
                type="button"
                id={"remove-connection-#{connection.id}"}
                phx-click="remove_connection"
                phx-value-id={connection.id}
                data-confirm="Bankverbindung ohne Konten entfernen?"
                class={danger_pill_class()}
              >
                Entfernen
              </button>
            </div>
          </div>
        </div>
      </section>

      <div
        :if={@tan}
        id="tan-dialog"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4"
      >
        <div class="w-full max-w-md rounded-lg border border-base-300 bg-base-100 p-5 shadow-xl">
          <h2 class="text-sm font-medium">
            {if @tan["type"] == "password", do: "PIN erforderlich", else: "Freigabe erforderlich"}
          </h2>
          <p :if={@tan["title"]} class="mt-1 text-xs text-base-content/60">{@tan["title"]}</p>
          <p :if={@tan["text"]} class="mt-2 text-sm">{challenge_text(@tan["text"])}</p>

          <img
            :if={@tan["image_base64"]}
            src={"data:#{@tan["mime_type"] || "image/png"};base64,#{@tan["image_base64"]}"}
            alt="TAN-Challenge"
            class="mx-auto my-3 max-h-64"
          />

          <p :if={@tan["challenge"]} class="my-2 break-all font-mono text-sm tracking-widest">
            {@tan["challenge"]}
          </p>

          <form id="tan-form" phx-submit="submit-tan" class="mt-4 space-y-3">
            <%!-- The FinTS login, readonly: shows which bank the PIN is for and lets
                 password managers pick the PIN saved for it. --%>
            <div :if={@tan["type"] == "password" and @tan["username"]}>
              <label class="block text-xs text-base-content/60" for="tan-username">Anmeldename</label>
              <input
                id="tan-username"
                type="text"
                value={@tan["username"]}
                autocomplete="username"
                readonly
                tabindex="-1"
                class={[input_class(), "cursor-default"]}
              />
            </div>
            <label class="block text-xs text-base-content/60" for="tan-secret">
              {if @tan["type"] == "password", do: "PIN", else: "TAN"}
            </label>
            <input
              id="tan-secret"
              name="tan"
              type="password"
              autocomplete={
                if @tan["type"] == "password", do: "current-password", else: "one-time-code"
              }
              required={@tan["type"] == "password" or not decoupled_tan?(@tan)}
              class={input_class()}
              autofocus
            />
            <p :if={@tan["type"] == "password"} class="text-xs text-base-content/60">
              Die PIN wird nur an die Bank übergeben und nicht gespeichert.
            </p>
            <p :if={decoupled_tan?(@tan)} class="text-xs text-base-content/60">
              Bestätige die Freigabe in der Banking-App und klicke hier auf „Bestätigen“.
              Das Feld kann leer bleiben.
            </p>
            <p
              :if={@tan["type"] != "password" and not decoupled_tan?(@tan)}
              class="text-xs text-base-content/60"
            >
              Gib die angezeigte TAN ein.
            </p>
            <div class="flex gap-2">
              <button
                type="submit"
                class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content"
              >
                Bestätigen
              </button>
              <button
                type="button"
                phx-click="cancel-tan"
                class="rounded-md px-3 py-1.5 text-sm text-base-content/70 hover:bg-base-200"
              >
                Abbrechen
              </button>
            </div>
          </form>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :a, :map, required: true
  attr :depth, :integer, required: true
  attr :unassigned_count, :integer, required: true
  attr :icons, :map, default: %{}

  defp account_row(assigns) do
    ~H"""
    <div
      id={"account-row-#{@a.id}"}
      data-depth={@depth}
      tabindex="0"
      class={[
        "group/row tree-indent flex flex-wrap items-center gap-x-3 gap-y-2 rounded-xl py-2.5 pr-3",
        "outline-none transition-colors md:flex-nowrap",
        "hover:bg-[var(--bg-base)] focus-within:bg-[var(--bg-base)]",
        @a.closed && "opacity-60"
      ]}
      style={indent(@depth)}
    >
      <span
        :if={hero_icon?(@a.icon)}
        class="grid size-9 shrink-0 place-items-center rounded-lg bg-[var(--bg-soft)] text-muted"
      >
        <.icon name={@a.icon} class="size-4" />
      </span>
      <FinanceWeb.MerchantIcon.bank_tile
        :if={not hero_icon?(@a.icon)}
        name={@a.bank || @a.name}
        fallback={@a.name}
        icons={@icons}
      />
      <div class="min-w-0 flex-1">
        <div class="flex items-center gap-2">
          <span class="truncate text-[13.5px] font-medium text-strong">{@a.name}</span>
          <span
            :if={@a.closed}
            class="shrink-0 rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] text-muted"
          >
            geschlossen
          </span>
        </div>
        <div class="truncate text-xs text-muted">
          {account_details(@a)}
        </div>
      </div>
      <div class={row_actions_class()}>
        <button
          :if={@unassigned_count > 0}
          type="button"
          phx-click="assign_unassigned"
          phx-value-id={@a.id}
          data-confirm={assign_confirm_message(@a, @unassigned_count)}
          title={"#{@unassigned_count} ungezuordnete Buchungen diesem Konto zuweisen"}
          class={accent_pill_class()}
        >
          Buchungen zuordnen
        </button>
        <button type="button" phx-click="edit" phx-value-id={@a.id} class={small_pill_class()}>
          Bearbeiten
        </button>
        <button
          type="button"
          phx-click="delete"
          phx-value-id={@a.id}
          data-confirm={delete_confirm_message(@a)}
          class={danger_pill_class()}
        >
          Löschen
        </button>
      </div>
      <div class="shrink-0 text-right md:w-36">
        <div class={["text-[13.5px] font-medium tabular-nums", balance_class(@a.balances)]}>
          {Format.sums(@a.balances)}
        </div>
        <%!-- Too wide for phones: it would squeeze the account name. --%>
        <div
          :if={stored_balance_differs?(@a)}
          class="hidden text-[11px] tabular-nums text-muted sm:block"
          title="Saldo laut Bank bzw. Startsaldo"
        >
          Saldo {Format.amount(@a.balance, @a.currency)}
          <span :if={@a.balance_date}>· {format_date(@a.balance_date)}</span>
        </div>
      </div>
    </div>
    """
  end

  # Type, bank, IBAN and booking count — whatever is known — in one line.
  defp account_details(account) do
    [
      account.type,
      account.bank,
      format_iban(account.iban),
      "#{account.transaction_count} #{ngettext("Buchung", "Buchungen", account.transaction_count)}"
    ]
    |> Enum.reject(&blank?/1)
    |> Enum.join(" · ")
  end

  # Row actions show on hover or focus, so the row stays on one line. Touch
  # devices have no hover: the row is focusable, the first tap reveals the
  # actions, the second one hits them. From tablet width on they fade in
  # within the row and hidden actions ignore taps; on phones they open on a
  # line of their own below the name.
  defp row_actions_class do
    "order-last hidden w-full shrink-0 items-center gap-1.5 pl-12 transition-opacity " <>
      "group-focus-within/row:flex " <>
      "md:pointer-events-none md:order-none md:flex md:w-auto md:pl-0 md:opacity-0 " <>
      "md:group-hover/row:pointer-events-auto md:group-hover/row:opacity-100 " <>
      "md:group-focus-within/row:pointer-events-auto md:group-focus-within/row:opacity-100"
  end

  defp pill_class do
    "inline-flex cursor-pointer items-center gap-1.5 rounded-full bg-[var(--bg-soft)] px-3.5 py-1.5 " <>
      "text-[13px] font-medium text-strong transition hover:bg-[var(--border-strong)] active:scale-[0.98]"
  end

  defp primary_pill_class do
    "inline-flex cursor-pointer items-center gap-1.5 rounded-full bg-[var(--accent)] px-3.5 py-1.5 " <>
      "text-[13px] font-medium text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] " <>
      "active:scale-[0.98]"
  end

  # The stored balance (from the bank or entered by hand) only needs a line of
  # its own when bookings moved the current balance away from it.
  defp stored_balance_differs?(account) do
    Format.amount(account.balance, account.currency) != Format.sums(account.balances)
  end

  defp small_pill_class do
    "inline-flex cursor-pointer items-center gap-1 rounded-full bg-[var(--bg-soft)] px-2.5 py-1 text-xs " <>
      "font-medium text-strong transition hover:bg-[var(--border-strong)] disabled:cursor-not-allowed " <>
      "disabled:opacity-40"
  end

  defp danger_pill_class do
    "inline-flex cursor-pointer items-center gap-1 rounded-full bg-[var(--negative-soft)] px-2.5 py-1 text-xs " <>
      "font-medium text-[var(--negative)] transition hover:brightness-95"
  end

  attr :started_at, DateTime, default: nil, doc: "start of a running sync, nil when idle"
  attr :now, DateTime, required: true

  defp sync_label(%{started_at: nil} = assigns) do
    ~H"""
    <.icon name="hero-arrow-path-mini" class="size-3.5" /> Jetzt synchronisieren
    """
  end

  defp sync_label(assigns) do
    ~H"""
    <.icon name="hero-arrow-path-mini" class="size-3.5 motion-safe:animate-spin" /> Wird abgerufen …
    <span class="tabular-nums">{elapsed(@started_at, @now)}</span>
    """
  end

  defp elapsed(started_at, now) do
    seconds = max(DateTime.diff(now, started_at), 0)

    "#{div(seconds, 60)}:#{seconds |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"
  end

  defp accent_pill_class do
    "inline-flex cursor-pointer items-center gap-1 rounded-full bg-[var(--accent-soft)] px-2.5 py-1 text-xs " <>
      "font-medium text-[var(--accent)] transition hover:brightness-95 disabled:cursor-not-allowed " <>
      "disabled:opacity-40"
  end

  # Confirmation dialog for "Konto entfernen" (SPECIFICATION.md §6.2): names
  # the account and warns that its bookings are removed as well.
  defp delete_confirm_message(%{name: name, transaction_count: 0}) do
    ~s|Sind Sie sicher, dass Sie das Konto „#{name}" entfernen wollen?|
  end

  defp delete_confirm_message(%{name: name, transaction_count: n}) when n > 0 do
    ~s|Sind Sie sicher, dass Sie das Konto „#{name}" entfernen wollen? Alle #{n} #{ngettext("Buchung", "Buchungen", n)} dieses Kontos werden ebenfalls entfernt.|
  end

  defp delete_confirm_message(%{name: name}) do
    ~s|Sind Sie sicher, dass Sie das Konto „#{name}" entfernen wollen?|
  end

  defp assign_confirm_message(%{name: name}, count) do
    ~s|#{count} #{ngettext("ungezuordnete Buchung", "ungezuordnete Buchungen", count)} dem Konto „#{name}" zuweisen?|
  end

  # The type list plus the currently stored value, so provider-supplied labels
  # outside the manual list survive an edit instead of silently resetting.
  defp type_options(current) do
    types = Account.account_types()

    if current in types or is_nil(current), do: types, else: [current | types]
  end

  defp hero_icon?("hero-" <> _), do: true
  defp hero_icon?(_), do: false

  defp icon_name(name, fallback) do
    if hero_icon?(name), do: name, else: fallback
  end

  # Render an IBAN with 4-character grouping for readability.
  defp format_iban(nil), do: ""

  defp format_iban(iban) when is_binary(iban) do
    iban
    |> String.replace(~r/(.{4})/, "\\1 ")
    |> String.trim()
  end

  defp status_label("active"), do: "Verbunden"
  defp status_label("pending"), do: "Autorisierung läuft"
  defp status_label("expired"), do: "Abgelaufen"
  defp status_label("denied"), do: "Abgelehnt"
  defp status_label("revoked"), do: "Getrennt"
  defp status_label("error"), do: "Fehler"
  defp status_label(_), do: "Unbekannt"

  defp consent_expiring?(%{consent_valid_until: %DateTime{} = valid_until}) do
    DateTime.compare(valid_until, DateTime.add(DateTime.utc_now(), 7, :day)) in [:lt, :eq]
  end

  defp consent_expiring?(_connection), do: false

  defp broker_provider("trade_republic"), do: :trade_republic
  defp broker_provider("hanseatic"), do: :hanseatic

  defp broker_provider_param("trade_republic"), do: "trade_republic"
  defp broker_provider_param("hanseatic"), do: "hanseatic"

  # Colour of the status dot next to a connection's name.
  defp status_class("active"), do: "bg-[var(--positive)]"
  defp status_class("pending"), do: "bg-warning"

  defp status_class(status) when status in ["expired", "denied", "error"],
    do: "bg-[var(--negative)]"

  defp status_class(_), do: "bg-[var(--text-muted)]"

  defp format_date(%Date{} = d), do: Calendar.strftime(d, "%d.%m.%Y")
  defp format_date(%DateTime{} = dt), do: Calendar.strftime(dt, "%d.%m.%Y")

  defp format_datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%d.%m.%Y %H:%M")
  defp format_datetime(_), do: "—"

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(s) when is_binary(s), do: String.trim(s) == ""

  defp balance_class([]), do: "text-muted"
  defp balance_class([{_currency, balance} | _]), do: balance_class(balance)

  # Balances stay neutral; only an overdrawn one is red.
  defp balance_class(%Decimal{} = balance) do
    cond do
      Decimal.negative?(balance) -> "text-[var(--negative)]"
      Decimal.equal?(balance, 0) -> "text-muted"
      true -> "text-strong"
    end
  end
end
