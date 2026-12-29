defmodule FinanceWeb.StatementSettingsLive do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.StatementSetting
  alias Finance.Statements

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:running_account_id, nil)
     |> assign(:task_pid, nil)
     |> assign(:challenge, nil)
     |> load_settings()}
  end

  @impl true
  def handle_event("save", params, socket) do
    scope = socket.assigns.current_scope
    account = find_account(scope, params["account_id"])

    if account do
      attrs = %{
        "enabled" => params["enabled"] == "true",
        "automatic" => params["automatic"] == "true",
        "interval_months" => params["interval_months"],
        "day_of_month" => params["day_of_month"],
        "protocol" => params["protocol"]
      }

      case Statements.update_setting(scope, account, attrs) do
        {:ok, _setting} ->
          {:noreply,
           socket
           |> load_settings()
           |> put_flash(:info, "Einstellungen für #{account.name} gespeichert.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, put_flash(socket, :error, changeset_error(changeset))}
      end
    else
      {:noreply, put_flash(socket, :error, "Konto nicht gefunden.")}
    end
  end

  def handle_event("fetch", %{"account_id" => account_id}, socket) do
    scope = socket.assigns.current_scope
    account = find_account(scope, account_id)

    cond do
      is_nil(account) ->
        {:noreply, put_flash(socket, :error, "Konto nicht gefunden.")}

      socket.assigns.running_account_id ->
        {:noreply, put_flash(socket, :info, "Es läuft bereits ein Abruf.")}

      true ->
        start_fetch(socket, account)
    end
  end

  def handle_event("submit-tan", %{"tan" => secret}, socket) do
    if socket.assigns.task_pid do
      send(socket.assigns.task_pid, {:tan_response, secret})
    end

    {:noreply, assign(socket, challenge: nil)}
  end

  def handle_event("cancel-tan", _params, socket) do
    if socket.assigns.task_pid do
      send(socket.assigns.task_pid, {:tan_response, {:error, :user_cancelled}})
    end

    {:noreply, assign(socket, challenge: nil)}
  end

  @impl true
  def handle_info({:statements_challenge, task_pid, challenge}, socket) do
    {:noreply,
     assign(socket, challenge: challenge, task_pid: task_pid, running_account_id: :pending)}
  end

  def handle_info({:statements_result, task_pid, result}, socket) do
    if socket.assigns.task_pid == task_pid do
      {:noreply,
       socket
       |> assign(running_account_id: nil, task_pid: nil, challenge: nil)
       |> load_settings()
       |> put_flash(:info, result_message(result))
       |> maybe_put_error(result)}
    else
      {:noreply, socket}
    end
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # session data and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket) do
    if socket.assigns.task_pid == pid do
      {:noreply,
       socket
       |> assign(running_account_id: nil, task_pid: nil, challenge: nil)
       |> put_flash(:error, "Abruf abgebrochen.")}
    else
      {:noreply, socket}
    end
  end

  defp start_fetch(socket, account) do
    scope = socket.assigns.current_scope
    live_view = self()

    case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
           on_challenge = fn challenge ->
             send(live_view, {:statements_challenge, self(), challenge})

             receive do
               {:tan_response, secret} when is_binary(secret) -> secret
               {:tan_response, {:error, reason}} -> {:error, reason}
             after
               300_000 -> {:error, :tan_timeout}
             end
           end

           result = Statements.fetch(scope, account, mode: :manual, on_challenge: on_challenge)
           send(live_view, {:statements_result, self(), result})
         end) do
      {:ok, pid} ->
        Process.monitor(pid)
        {:noreply, assign(socket, running_account_id: account.id, task_pid: pid, challenge: nil)}

      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Abruf konnte nicht gestartet werden: #{inspect(reason)}")}
    end
  end

  defp load_settings(socket) do
    socket
    |> assign(:rows, Statements.settings_overview(socket.assigns.current_scope))
    |> assign(:intervals, StatementSetting.intervals())
    |> assign(:protocols, StatementSetting.protocols())
  end

  defp find_account(_scope, nil), do: nil

  defp find_account(scope, account_id) do
    case Integer.parse(to_string(account_id)) do
      {id, ""} -> Enum.find(Accounts.list_accounts(scope), &(&1.id == id))
      _ -> nil
    end
  end

  defp result_message({:ok, summary}), do: Statements.summary_message(summary)
  defp result_message({:error, reason}), do: Statements.error_message(reason)

  defp maybe_put_error(socket, {:ok, %{errors: [{_name, reason} | _]}}),
    do: put_flash(socket, :error, Statements.error_message(reason))

  defp maybe_put_error(socket, _result), do: socket

  defp capability_label({:ok, "fints"}), do: "FinTS/HBCI"
  defp capability_label({:ok, protocol}), do: protocol
  defp capability_label({:error, _reason}), do: nil

  defp capability_error({:ok, _protocol}), do: nil
  defp capability_error({:error, reason}), do: Statements.error_message(reason)

  defp interval_label(1), do: "Monatlich"
  defp interval_label(3), do: "Alle 3 Monate"
  defp interval_label(6), do: "Halbjährlich"
  defp interval_label(12), do: "Jährlich"
  defp interval_label(months), do: "Alle #{months} Monate"

  defp status_label("new"), do: "Neue Auszüge gespeichert"
  defp status_label("empty"), do: "Keine neuen Auszüge"
  defp status_label("error"), do: "Fehler"
  defp status_label(_), do: "—"

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")
  defp format_date(_), do: "—"

  defp format_datetime(%NaiveDateTime{} = datetime),
    do: Calendar.strftime(datetime, "%d.%m.%Y %H:%M")

  defp format_datetime(_), do: "—"

  defp changeset_error(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {_field, {message, _opts}} -> message end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Kontoauszüge abrufen
        <:subtitle>
          Elektronische Kontoauszüge automatisch oder per Knopfdruck von der Bank laden
        </:subtitle>
        <:actions>
          <.link
            navigate={~p"/statements"}
            class="inline-flex h-9 items-center gap-1.5 rounded-lg border border-base-300 bg-base-100 px-3 text-sm font-medium text-base-content/80 shadow-sm transition-colors hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-arrow-left-mini" class="size-4" /> Zum Archiv
          </.link>
        </:actions>
      </.header>

      <div class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4 text-sm text-base-content/70">
        <p>
          Auszüge werden über FinTS/HBCI direkt bei der Bank abgerufen und im
          Kontoauszugs-Archiv gespeichert. Abrufe ohne neue Auszüge werden am
          Folgetag wiederholt.
        </p>
      </div>

      <div
        :if={@rows == []}
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Konten vorhanden.
      </div>

      <div class="space-y-4">
        <article
          :for={row <- @rows}
          id={"statement-setting-#{row.account.id}"}
          class="rounded-xl border border-base-300 bg-base-100 p-4 shadow-sm"
        >
          <div class="mb-3 flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 class="text-sm font-semibold">{row.account.name}</h2>
              <p class="text-xs text-base-content/60">
                {row.account.bank || "Ohne Bank"}
                <span :if={row.account.iban}>{" · " <> row.account.iban}</span>
              </p>
            </div>
            <div class="flex items-center gap-2">
              <span
                :if={capability_label(row.capability)}
                class="rounded-full bg-emerald-500/10 px-2 py-0.5 text-[11px] font-medium text-emerald-700"
              >
                {capability_label(row.capability)}
              </span>
              <span
                :if={capability_error(row.capability)}
                class="rounded-full bg-base-200 px-2 py-0.5 text-[11px] font-medium text-base-content/60"
              >
                Nicht verfügbar
              </span>
            </div>
          </div>

          <p
            :if={capability_error(row.capability)}
            class="mb-3 rounded-md border border-amber-500/30 bg-amber-500/5 px-3 py-2 text-xs text-amber-800"
          >
            {capability_error(row.capability)}
          </p>

          <%!-- `group` lets the checkboxes below react to "Abruf aktiv" before saving --%>
          <form
            id={"statement-setting-form-#{row.account.id}"}
            phx-submit="save"
            class="group space-y-3"
          >
            <input type="hidden" name="account_id" value={row.account.id} />

            <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <label class="flex items-center gap-2 text-sm">
                <input
                  type="checkbox"
                  name="enabled"
                  value="true"
                  checked={row.setting.enabled}
                  class="size-4 rounded border-base-300"
                /> Abruf aktiv
              </label>

              <label
                id={"statement-automatic-#{row.account.id}"}
                class="flex items-center gap-2 text-sm transition-opacity [.group:has([name=enabled]:not(:checked))_&]:pointer-events-none [.group:has([name=enabled]:not(:checked))_&]:opacity-40"
              >
                <input
                  type="checkbox"
                  name="automatic"
                  value="true"
                  checked={row.setting.automatic}
                  class="size-4 rounded border-base-300"
                /> Automatisch
              </label>

              <label class="text-sm">
                <span class="block text-xs text-base-content/60">Rhythmus</span>
                <select
                  name="interval_months"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-2 py-1.5 text-sm"
                >
                  <option
                    :for={interval <- @intervals}
                    value={interval}
                    selected={row.setting.interval_months == interval}
                  >
                    {interval_label(interval)}
                  </option>
                </select>
              </label>

              <label class="text-sm">
                <span class="block text-xs text-base-content/60">Fester Tag</span>
                <select
                  name="day_of_month"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-2 py-1.5 text-sm"
                >
                  <option
                    :for={day <- 1..28}
                    value={day}
                    selected={row.setting.day_of_month == day}
                  >
                    {day}.
                  </option>
                </select>
              </label>

              <label class="text-sm">
                <span class="block text-xs text-base-content/60">Protokoll</span>
                <select
                  name="protocol"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-2 py-1.5 text-sm"
                >
                  <option
                    :for={protocol <- @protocols}
                    value={protocol}
                    selected={row.setting.protocol == protocol}
                  >
                    {capability_label({:ok, protocol}) || protocol}
                  </option>
                </select>
              </label>
            </div>

            <div class="flex flex-wrap items-center justify-between gap-3 border-t border-base-300 pt-3">
              <p class="text-xs text-base-content/60">
                Nächster Abruf: {format_date(row.setting.next_run_on)}
                <span
                  id={"statement-manual-hint-#{row.account.id}"}
                  class="hidden font-medium text-amber-700 [.group:has([name=enabled]:checked):not(:has([name=automatic]:checked))_&]:inline"
                >
                  · Kein automatischer Abruf, nur über „Jetzt abrufen“
                </span>
                <span :if={row.setting.last_run_at}>
                  · Letzter Abruf: {format_datetime(row.setting.last_run_at)} ({status_label(
                    row.setting.last_status
                  )})
                </span>
              </p>

              <div class="flex items-center gap-2">
                <button
                  type="submit"
                  class="rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm font-medium hover:bg-base-200"
                >
                  Speichern
                </button>
                <button
                  type="button"
                  id={"fetch-statement-#{row.account.id}"}
                  phx-click="fetch"
                  phx-value-account_id={row.account.id}
                  disabled={capability_error(row.capability) != nil or @running_account_id != nil}
                  class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content disabled:cursor-not-allowed disabled:opacity-50"
                >
                  {if @running_account_id == row.account.id,
                    do: "Abruf läuft …",
                    else: "Jetzt abrufen"}
                </button>
              </div>
            </div>

            <p
              :if={row.setting.last_error}
              class="rounded-md border border-error/30 bg-error/5 px-3 py-2 text-xs text-error"
            >
              {row.setting.last_error}
            </p>

            <details
              :if={row.setting.last_log not in [nil, ""]}
              class="rounded-md border border-base-300 bg-base-200/40 p-2"
            >
              <summary class="cursor-pointer text-xs text-base-content/70">Protokoll</summary>
              <pre class="mt-2 max-h-48 overflow-auto whitespace-pre-wrap text-[11px] text-base-content/60">{row.setting.last_log}</pre>
            </details>
          </form>
        </article>
      </div>

      <div
        :if={@challenge}
        id="tan-dialog"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4"
      >
        <div class="w-full max-w-md rounded-lg border border-base-300 bg-base-100 p-5 shadow-xl">
          <h2 class="text-sm font-medium">
            {if @challenge["type"] == "password",
              do: "PIN erforderlich",
              else: "Freigabe erforderlich"}
          </h2>
          <p :if={@challenge["title"]} class="mt-1 text-xs text-base-content/60">
            {@challenge["title"]}
          </p>
          <p :if={@challenge["text"]} class="mt-2 text-sm">{@challenge["text"]}</p>

          <img
            :if={@challenge["image_base64"]}
            src={"data:#{@challenge["mime_type"] || "image/png"};base64,#{@challenge["image_base64"]}"}
            alt="TAN-Challenge"
            class="mx-auto my-3 max-h-64"
          />

          <p :if={@challenge["challenge"]} class="my-2 break-all font-mono text-sm tracking-widest">
            {@challenge["challenge"]}
          </p>

          <form id="tan-form" phx-submit="submit-tan" class="mt-4 space-y-3">
            <label class="block text-xs text-base-content/60" for="tan-secret">
              {if @challenge["type"] == "password", do: "PIN", else: "TAN"}
            </label>
            <input
              id="tan-secret"
              name="tan"
              type="password"
              autocomplete="one-time-code"
              required={@challenge["type"] == "password"}
              class={input_class()}
              autofocus
            />
            <p :if={@challenge["type"] == "password"} class="text-xs text-base-content/60">
              Die PIN wird nur an die Bank übergeben und nicht dauerhaft gespeichert.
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
end
