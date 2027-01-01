defmodule FinanceWeb.ConnectLive do
  @moduledoc """
  Guided account setup (SPECIFICATION.md §8.2).

  Four steps: identify the bank, pick the connection method, enter the
  provider-specific credentials, and finish. The wizard only offers what the
  app can actually execute — Enable Banking's PSD2 consent when it is enabled,
  the Trade Republic and Hanseatic web logins, FinTS setup through the native
  Elixir client, and offline accounts.
  """

  use FinanceWeb, :live_view

  alias Finance.Account
  alias Finance.Accounts
  alias Finance.Banking
  alias Finance.Banking.BankDirectory
  alias Finance.Banking.FintsDirectory

  @steps [
    {:bank, "Bank", 1},
    {:protocol, "Verfahren", 2},
    {:credentials, "Zugang", 3},
    {:done, "Fertig", 4}
  ]

  @protocol_ids %{
    "psd2" => :psd2,
    "trade_republic" => :trade_republic,
    "hanseatic" => :hanseatic,
    "fints" => :fints,
    "offline" => :offline
  }

  @currencies ~w(EUR USD CHF GBP)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:step, :bank)
     |> assign(:mode, "identifier")
     |> assign(:bank, nil)
     |> assign(:protocols, [])
     |> assign(:protocol, nil)
     |> assign(:broker_sync, nil)
     |> assign(:aspsps, [])
     |> assign(:services, services([]))
     |> assign(:aspsps_loaded, false)
     |> assign(:aspsp_error, nil)
     |> assign(:bank_search, "")
     |> assign(:service_limit, 100)
     |> assign(:identifier, "")
     |> assign(:bank_name, "")
     |> assign(:form_error, nil)
     |> assign(:account_form, nil)
     |> assign(:connection, nil)
     |> assign(:accounts, [])
     |> assign(:done_bank, nil)
     |> assign(:fints_profiles, [])
     |> assign(:fints_profile, nil)
     |> assign(:fints_profiles_error, nil)
     |> assign(:fints_mode, :existing)
     |> assign(:fints_form, nil)
     |> assign(:fints_form_error, nil)
     |> assign(:sending, false)
     |> assign(:tan, nil)
     |> assign(:tan_task, nil)
     |> assign(:steps, @steps)
     |> assign(:currencies, @currencies)}
  end

  @impl true
  def handle_params(%{"verbunden" => id}, _uri, socket) do
    {:noreply, open_connection(socket, id)}
  end

  def handle_params(_params, _uri, socket) do
    if socket.assigns.aspsps_loaded or not connected?(socket) do
      {:noreply, socket}
    else
      {:noreply, load_aspsps(socket)}
    end
  end

  @impl true
  def handle_event("switch_mode", %{"mode" => mode}, socket)
      when mode in ["identifier", "list"] do
    {:noreply, assign(socket, mode: mode, form_error: nil)}
  end

  def handle_event("identify", params, socket) do
    identifier = params["identifier"] || ""
    bank_name = params["bank_name"] || ""

    case identify_bank(identifier, bank_name, socket.assigns.aspsps) do
      {:ok, bank} ->
        {:noreply, go_to_protocol(socket, bank)}

      {:error, message} ->
        {:noreply,
         assign(socket,
           identifier: identifier,
           bank_name: bank_name,
           form_error: message
         )}
    end
  end

  def handle_event("filter_banks", %{"search" => search}, socket) do
    {:noreply, assign(socket, :bank_search, search)}
  end

  def handle_event("choose_service", %{"name" => name} = params, socket) do
    country = params["country"] || "DE"
    aspsp = match_aspsp(socket.assigns.aspsps, BankDirectory.normalize_name(name))

    blz = blank_to_nil(params["blz"])

    bank = %{name: name, country: country, blz: blz, iban: nil, aspsp: aspsp}
    {:noreply, go_to_protocol(socket, bank)}
  end

  def handle_event("choose_protocol", %{"protocol" => id}, socket) do
    case Map.get(@protocol_ids, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Unbekanntes Verbindungsverfahren.")}

      protocol ->
        {:noreply, open_credentials(socket, protocol)}
    end
  end

  def handle_event("start_psd2", _params, socket) do
    %{bank: bank, current_scope: scope} = socket.assigns
    aspsp = bank.aspsp || %{"name" => bank.name, "country" => bank.country}

    case Banking.start_auth(scope, aspsp, Banking.callback_url(),
           metadata: %{"return_to" => "accounts_connect"}
         ) do
      {:ok, %{url: url}} ->
        {:noreply, redirect(socket, external: url)}

      {:error, :already_connected} ->
        {:noreply,
         put_flash(socket, :error, "Für diese Bank besteht bereits eine aktive Verbindung.")}

      {:error, :psd2_disabled} ->
        {:noreply, put_flash(socket, :error, "PSD2 ist deaktiviert.")}

      {:error, :not_configured} ->
        {:noreply, put_flash(socket, :error, "Enable Banking ist nicht konfiguriert.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Bankverbindung konnte nicht gestartet werden.")}
    end
  end

  def handle_event("select_fints_profile", %{"profile" => profile}, socket) do
    if profile in socket.assigns.fints_profiles do
      {:noreply, assign(socket, :fints_profile, profile)}
    else
      {:noreply, put_flash(socket, :error, "Unbekanntes FinTS-Profil.")}
    end
  end

  def handle_event("fints_mode", %{"mode" => mode}, socket) when mode in ["existing", "new"] do
    mode = if mode == "new", do: :new, else: :existing
    form = socket.assigns.fints_form || new_fints_form(socket.assigns.bank)

    {:noreply, assign(socket, fints_mode: mode, fints_form: form, fints_form_error: nil)}
  end

  def handle_event("fints_form_change", %{"fints" => attrs}, socket) do
    form = Map.merge(socket.assigns.fints_form || %{}, attrs)
    {:noreply, assign(socket, fints_form: form, fints_form_error: nil)}
  end

  def handle_event("create_fints_profile", %{"fints" => attrs}, socket) do
    form = Map.merge(socket.assigns.fints_form || %{}, attrs)

    case validate_fints_form(form, socket.assigns.fints_profiles) do
      :ok ->
        start_fints_setup(socket, form)

      {:error, message} ->
        {:noreply, assign(socket, fints_form: form, fints_form_error: message)}
    end
  end

  def handle_event("start_fints", _params, %{assigns: %{sending: true}} = socket) do
    {:noreply, put_flash(socket, :error, "Es läuft bereits eine FinTS-Freigabe.")}
  end

  def handle_event("start_fints", _params, socket) do
    profile = socket.assigns.fints_profile

    cond do
      is_nil(profile) ->
        {:noreply, put_flash(socket, :error, "Bitte ein FinTS-Profil wählen.")}

      profile not in socket.assigns.fints_profiles ->
        {:noreply, put_flash(socket, :error, "Unbekanntes FinTS-Profil.")}

      true ->
        start_fints_sync(socket, profile)
    end
  end

  def handle_event("submit_fints_tan", %{"tan" => secret}, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:fints_response, secret})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  def handle_event("cancel_fints_tan", _params, socket) do
    if socket.assigns.tan_task do
      send(socket.assigns.tan_task, {:fints_response, {:error, :user_cancelled}})
    end

    {:noreply, assign(socket, tan: nil, tan_task: nil)}
  end

  # Accounts without bank access (a card, cash) need no bank to start with:
  # go straight to the offline form.
  def handle_event("offline_without_bank", _params, socket) do
    bank = %{name: nil, country: "DE", blz: nil, iban: nil, aspsp: nil}

    {:noreply,
     socket
     |> assign(bank: bank, protocols: [:offline], form_error: nil)
     |> open_credentials(:offline)}
  end

  def handle_event("validate_offline", %{"account" => attrs}, socket) do
    changeset =
      Accounts.change_account(%Account{}, attrs)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :account_form, to_form(changeset))}
  end

  def handle_event("save_offline", %{"account" => attrs}, socket) do
    case Accounts.create_account(socket.assigns.current_scope, attrs) do
      {:ok, account} ->
        {:noreply,
         assign(socket,
           step: :done,
           connection: nil,
           accounts: [account],
           done_bank: account.bank || account.name,
           protocol: nil,
           account_form: nil
         )}

      {:error, changeset} ->
        {:noreply, assign(socket, :account_form, to_form(changeset))}
    end
  end

  def handle_event("back", _params, %{assigns: %{step: :protocol}} = socket) do
    {:noreply, assign(socket, step: :bank, bank: nil, protocols: [], protocol: nil)}
  end

  # Back from the offline form without a bank: there is no protocol step.
  def handle_event(
        "back",
        _params,
        %{assigns: %{step: :credentials, bank: %{name: nil}}} = socket
      ) do
    {:noreply,
     assign(socket, step: :bank, bank: nil, protocols: [], protocol: nil, account_form: nil)}
  end

  def handle_event("back", _params, %{assigns: %{step: :credentials}} = socket) do
    {:noreply,
     assign(socket,
       step: :protocol,
       protocol: nil,
       broker_sync: nil,
       account_form: nil,
       fints_profile: nil,
       fints_form_error: nil
     )}
  end

  def handle_event("restart", _params, socket) do
    {:noreply, socket |> reset() |> maybe_load_aspsps()}
  end

  @impl true
  def handle_info({:fints_challenge, task_pid, challenge}, socket) do
    {:noreply, assign(socket, tan: challenge, tan_task: task_pid, sending: true)}
  end

  def handle_info({:fints_sync_result, _task_pid, result}, socket) do
    socket = assign(socket, tan: nil, tan_task: nil, sending: false)

    case result do
      {:ok, summary} ->
        {:noreply, finish_fints(socket, summary)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, fints_error(reason))}
    end
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # session data and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    if socket.assigns.sending do
      {:noreply,
       socket
       |> assign(tan: nil, tan_task: nil, sending: false)
       |> put_flash(:error, "Die FinTS-Kommunikation wurde abgebrochen.")}
    else
      {:noreply, socket}
    end
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, :done}, socket) do
    {:noreply, finish_direct(socket)}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, {:flash, kind, message}}, socket) do
    {:noreply, put_flash(socket, kind, message)}
  end

  def handle_info({FinanceWeb.BrokerSyncComponent, :closed}, socket) do
    {:noreply, assign(socket, step: :protocol, broker_sync: nil)}
  end

  ## Step transitions

  defp go_to_protocol(socket, bank) do
    {profiles, profiles_error} = load_fints_profiles(socket.assigns.current_scope)

    assign(socket,
      step: :protocol,
      bank: bank,
      protocols: protocols_for(bank),
      fints_profiles: profiles,
      fints_profile: nil,
      fints_profiles_error: profiles_error,
      form_error: nil
    )
  end

  defp open_credentials(socket, :offline) do
    bank = socket.assigns.bank

    form =
      Accounts.change_account(%Account{iban: bank.iban, bank: bank.name, currency: "EUR"})
      |> to_form()

    assign(socket,
      step: :credentials,
      protocol: :offline,
      broker_sync: nil,
      account_form: form
    )
  end

  defp open_credentials(socket, :fints) do
    profiles = socket.assigns.fints_profiles

    # Preselect a profile only when its name matches the identified bank.
    # Otherwise the user has to choose explicitly, so a wizard started for one
    # bank cannot silently sync another bank's profile.
    profile = matching_profile(profiles, socket.assigns.bank)

    assign(socket,
      step: :credentials,
      protocol: :fints,
      broker_sync: nil,
      account_form: nil,
      fints_profile: profile,
      fints_mode: if(profiles == [] or is_nil(profile), do: :new, else: :existing),
      fints_form: new_fints_form(socket.assigns.bank),
      fints_form_error: nil
    )
  end

  defp open_credentials(socket, protocol)
       when protocol in [:trade_republic, :hanseatic] do
    assign(socket,
      step: :credentials,
      protocol: protocol,
      broker_sync: protocol,
      account_form: nil
    )
  end

  defp open_credentials(socket, :psd2) do
    assign(socket, step: :credentials, protocol: :psd2, broker_sync: nil, account_form: nil)
  end

  defp finish_direct(socket) do
    provider = provider_string(socket.assigns.broker_sync)

    connection =
      Enum.find(
        Banking.list_connections(socket.assigns.current_scope),
        &(&1.provider == provider)
      )

    assign(socket,
      step: :done,
      connection: connection,
      accounts: (connection && connection.accounts) || [],
      done_bank: connection && connection.aspsp_name,
      protocol: nil,
      broker_sync: nil
    )
  end

  defp start_fints_sync(socket, profile) do
    start_fints_task(socket, fn scope, on_challenge ->
      Banking.sync_fints(scope, profile, on_challenge: on_challenge)
    end)
  end

  defp start_fints_setup(socket, form) do
    profile = String.trim(form["profile"])

    params = %{
      profile: profile,
      bank_code: String.trim(form["bank_code"]),
      login: String.trim(form["login"]),
      customer: blank_to_nil(form["customer"]),
      server: String.trim(form["server"]),
      bank_name:
        existing_fints_connection(socket.assigns.current_scope, profile) ||
          socket.assigns.bank.name || profile
    }

    start_fints_task(socket, fn scope, on_challenge ->
      Banking.setup_fints_profile(scope, params, on_challenge: on_challenge)
    end)
  end

  defp start_fints_task(socket, work) do
    scope = socket.assigns.current_scope
    live_view = self()

    case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
           on_challenge = fn challenge ->
             send(live_view, {:fints_challenge, self(), challenge})

             receive do
               {:fints_response, secret} when is_binary(secret) -> secret
               {:fints_response, {:error, reason}} -> {:error, reason}
             after
               300_000 -> {:error, :tan_timeout}
             end
           end

           result = work.(scope, on_challenge)
           send(live_view, {:fints_sync_result, self(), result})
         end) do
      {:ok, pid} ->
        Process.monitor(pid)
        {:noreply, assign(socket, sending: true, tan: nil, tan_task: nil)}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "FinTS-Prozess konnte nicht gestartet werden: #{inspect(reason)}"
         )}
    end
  end

  defp finish_fints(socket, %{connection_id: id}) do
    connection =
      Enum.find(Banking.list_connections(socket.assigns.current_scope), &(&1.id == id))

    case connection do
      nil ->
        put_flash(
          socket,
          :error,
          "Der FinTS-Abruf war erfolgreich, aber die Verbindung wurde nicht gefunden."
        )

      connection ->
        assign(socket,
          step: :done,
          connection: connection,
          accounts: connection.accounts,
          done_bank: connection.aspsp_name,
          protocol: nil,
          broker_sync: nil,
          fints_profile: nil
        )
    end
  end

  defp fints_error(:missing_product_id),
    do: "FINTS_PRODUCT_ID ist nicht gesetzt."

  defp fints_error({:missing_param, key}),
    do: "Beim FinTS-Profil fehlt die Angabe #{key}."

  defp fints_error(:missing_hicaz),
    do:
      "Die Bank hat keine camt-Umsätze geliefert. Prüfe IBAN/BIC des Kontos und ob HKCAZ freigeschaltet ist."

  defp fints_error(:missing_hikaz),
    do: "Die Bank hat keine MT940-Umsätze geliefert, obwohl HKKAZ freigegeben ist."

  defp fints_error({:not_cleared, account}) do
    "Die Bank hat für Konto #{account} weder HKCAZ (camt) noch HKKAZ (MT940) freigegeben. " <>
      "Laut UPD darf dieses Konto keine Umsätze abrufen."
  end

  defp fints_error(:too_many_transaction_pages),
    do: "Die Bank hat zu viele Umsatz-Seiten geliefert. Bitte den Zeitraum eingrenzen."

  defp fints_error({:bank, responses}) do
    detail =
      responses
      |> Enum.map(fn response ->
        [response.code, response.text] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
      end)
      |> Enum.join("; ")

    "Die Bank hat den Abruf abgelehnt: #{detail}"
  end

  defp fints_error(:unknown_profile), do: "FinTS-Profil nicht gefunden."

  defp fints_error(:missing_state),
    do:
      "Für diese FinTS-Verbindung fehlt der gespeicherte Zustand. Bitte das Profil neu einrichten."

  defp fints_error(:pin_required), do: "PIN erforderlich."

  defp fints_error(:insecure_endpoint),
    do: "Die FinTS-URL muss mit https:// beginnen. Bitte das Profil neu einrichten."

  defp fints_error(:timeout), do: "Zeitüberschreitung beim FinTS-Abruf."

  defp fints_error({:challenge_failed, :user_cancelled}), do: "Freigabe abgebrochen."

  defp fints_error({:challenge_failed, :tan_timeout}),
    do: "Zeitüberschreitung bei der Freigabe."

  defp fints_error({:challenge_failed, reason}),
    do: "Freigabe fehlgeschlagen: #{inspect(reason)}"

  defp fints_error(reason), do: "FinTS-Abruf fehlgeschlagen: #{inspect(reason)}"

  defp open_connection(socket, id) do
    connection =
      Enum.find(
        Banking.list_connections(socket.assigns.current_scope),
        &(to_string(&1.id) == to_string(id))
      )

    case connection do
      nil ->
        socket
        |> put_flash(:error, "Die Bankverbindung wurde nicht gefunden.")
        |> reset()
        |> maybe_load_aspsps()

      connection ->
        assign(socket,
          step: :done,
          connection: connection,
          accounts: connection.accounts,
          done_bank: connection.aspsp_name,
          protocol: nil,
          broker_sync: nil
        )
    end
  end

  defp reset(socket) do
    assign(socket,
      step: :bank,
      bank: nil,
      protocols: [],
      protocol: nil,
      broker_sync: nil,
      connection: nil,
      accounts: [],
      done_bank: nil,
      account_form: nil,
      form_error: nil,
      identifier: "",
      bank_name: "",
      fints_profile: nil,
      fints_mode: :existing,
      fints_form: nil,
      fints_form_error: nil,
      sending: false,
      tan: nil,
      tan_task: nil
    )
  end

  ## Bank identification

  defp identify_bank(identifier, typed_name, aspsps) do
    with {:ok, %{blz: blz, iban: iban}} <- parse_identifier(identifier) do
      entry = BankDirectory.find_by_blz(blz) || FintsDirectory.find_by_blz(blz)
      name = blank_to_nil(typed_name) || (entry && entry.name)

      if is_nil(name) do
        {:error, "Bank nicht im Verzeichnis. Bitte den Banknamen angeben."}
      else
        aspsp = match_aspsp(aspsps, BankDirectory.normalize_name(name))
        {:ok, %{name: name, country: "DE", blz: blz, iban: iban, aspsp: aspsp}}
      end
    end
  end

  defp parse_identifier(value) do
    cleaned =
      value
      |> to_string()
      |> String.replace(~r/\s+/, "")
      |> String.upcase()

    cond do
      cleaned == "" ->
        {:error, "Bitte Bankleitzahl oder IBAN eingeben."}

      Regex.match?(~r/^\d{8}$/, cleaned) ->
        {:ok, %{blz: cleaned, iban: nil}}

      Regex.match?(~r/^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/, cleaned) ->
        validate_iban(cleaned)

      true ->
        {:error, "Bitte eine 8-stellige Bankleitzahl oder eine IBAN eingeben."}
    end
  end

  defp validate_iban(iban) do
    cond do
      String.slice(iban, 0, 2) != "DE" ->
        {:error, "Nur deutsche Banken werden unterstützt."}

      not valid_iban?(iban) ->
        {:error, "Die IBAN ist ungültig. Bitte prüfen Sie die Eingabe."}

      true ->
        {:ok, %{blz: String.slice(iban, 4, 8), iban: iban}}
    end
  end

  # ISO 13616 check digits: move the country code and check digits to the end,
  # replace letters with 10-35 and verify that the number is 1 modulo 97.
  defp valid_iban?(iban) do
    <<country::binary-size(2), check::binary-size(2), bban::binary>> = iban

    digits =
      (bban <> country <> check)
      |> String.to_charlist()
      |> Enum.map_join(fn
        char when char in ?0..?9 -> <<char>>
        char -> Integer.to_string(char - ?A + 10)
      end)

    rem(String.to_integer(digits), 97) == 1
  rescue
    _error -> false
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp match_aspsp(_aspsps, ""), do: nil

  defp match_aspsp(aspsps, normalized) do
    Enum.find(aspsps, &(BankDirectory.normalize_name(&1["name"]) == normalized)) ||
      Enum.find(aspsps, fn aspsp ->
        other = BankDirectory.normalize_name(aspsp["name"])

        other != "" &&
          (String.contains?(other, normalized) || String.contains?(normalized, other))
      end)
  end

  defp protocols_for(%{name: name} = bank) do
    normalized = BankDirectory.normalize_name(name)

    [
      if(Banking.psd2_enabled?() and bank.aspsp, do: :psd2),
      if(String.contains?(normalized, "traderepublic"), do: :trade_republic),
      if(String.contains?(normalized, "hanseatic"), do: :hanseatic),
      if(fints_bank?(normalized), do: :fints)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Kernel.++([:offline])
  end

  # Trade Republic and the Hanseatic Bank have no FinTS server.
  defp fints_bank?(normalized) do
    not String.contains?(normalized, "traderepublic") and
      not String.contains?(normalized, "hanseatic")
  end

  defp matching_profile(profiles, %{name: name}) do
    normalized = BankDirectory.normalize_name(name)

    Enum.find(profiles, fn profile ->
      candidate = BankDirectory.normalize_name(profile)

      normalized != "" and candidate != "" and
        (String.contains?(normalized, candidate) or String.contains?(candidate, normalized))
    end)
  end

  defp new_fints_form(bank) do
    %{
      "profile" => suggested_profile(bank.name),
      "bank_code" => default_bank_code(bank),
      "login" => "",
      "customer" => "",
      "server" => default_server(bank)
    }
  end

  defp suggested_profile(name) do
    cond do
      known_bank?(name, ["dkb", "kreditbank"]) ->
        "dkb"

      known_bank?(name, ["comdirect"]) ->
        "comdirect"

      true ->
        name
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9]+/, "-")
        |> String.trim("-")
        |> String.slice(0, 40)
        |> case do
          "" -> "fints"
          profile -> profile
        end
    end
  end

  defp default_bank_code(%{name: name} = bank) do
    cond do
      # comdirect's FinTS access uses the main bank code, not necessarily the
      # bank code of the individual account. Keep it editable.
      known_bank?(name, ["comdirect"]) ->
        "20041111"

      is_binary(bank[:blz]) and bank[:blz] != "" ->
        bank[:blz]

      known_bank?(name, ["dkb", "kreditbank"]) ->
        "12030000"

      true ->
        ""
    end
  end

  defp default_server(%{name: name} = bank) do
    cond do
      known_bank?(name, ["dkb", "kreditbank"]) -> "https://fints.dkb.de/fints"
      known_bank?(name, ["comdirect"]) -> "https://fints.comdirect.de/fints"
      entry = FintsDirectory.find_by_blz(bank[:blz]) -> entry.server
      true -> ""
    end
  end

  defp known_bank?(name, terms) do
    normalized = BankDirectory.normalize_name(name)
    Enum.any?(terms, &String.contains?(normalized, &1))
  end

  defp validate_fints_form(form, profiles) do
    profile = blank_to_nil(form["profile"])
    bank_code = blank_to_nil(form["bank_code"])
    login = blank_to_nil(form["login"])
    server = blank_to_nil(form["server"])

    cond do
      is_nil(profile) ->
        {:error, "Bitte einen Profilnamen angeben."}

      not Regex.match?(~r/^[A-Za-z0-9._-]+$/, profile) ->
        {:error,
         "Der Profilname darf nur Buchstaben, Zahlen, Punkt, Bindestrich und Unterstrich enthalten."}

      profile in profiles ->
        {:error, "Ein Profil mit diesem Namen existiert bereits."}

      is_nil(bank_code) or not Regex.match?(~r/^\d{8}$/, bank_code) ->
        {:error, "Bitte eine 8-stellige Bankleitzahl angeben."}

      is_nil(login) ->
        {:error, "Bitte den Anmeldenamen angeben."}

      is_nil(server) or not String.starts_with?(server, "https://") ->
        {:error, "Bitte eine FinTS-URL mit https:// angeben."}

      true ->
        :ok
    end
  end

  defp load_fints_profiles(scope) do
    profiles =
      scope
      |> Banking.list_connections()
      |> Enum.filter(&(&1.provider == "fints"))
      |> Enum.map(&get_in(&1.metadata || %{}, ["profile"]))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    {profiles, nil}
  end

  defp existing_fints_connection(scope, profile) do
    scope
    |> Banking.list_connections()
    |> Enum.find(fn connection ->
      connection.provider == "fints" and
        get_in(connection.metadata || %{}, ["profile"]) == profile
    end)
    |> case do
      nil -> nil
      connection -> connection.aspsp_name
    end
  end

  ## Provider list

  defp load_aspsps(socket) do
    if Banking.psd2_enabled?() do
      load_provider_aspsps(socket)
    else
      # PSD2 is off: no provider call and no setup hint, just the local
      # directories for FinTS and the direct integrations.
      assign(socket,
        aspsps: [],
        aspsps_loaded: true,
        aspsp_error: nil,
        services: services([])
      )
    end
  end

  defp load_provider_aspsps(socket) do
    case Banking.list_aspsps("DE") do
      {:ok, aspsps} ->
        assign(socket,
          aspsps: aspsps,
          aspsps_loaded: true,
          aspsp_error: nil,
          services: services(aspsps)
        )

      {:error, :not_configured} ->
        assign(socket,
          aspsps: [],
          aspsps_loaded: true,
          services: services([]),
          aspsp_error:
            "Enable Banking ist nicht konfiguriert. PSD2 steht nicht zur Verfügung; " <>
              "Direktanbindungen und Offline-Konten funktionieren weiterhin."
        )

      {:error, reason} ->
        assign(socket,
          aspsps: [],
          aspsps_loaded: true,
          services: services([]),
          aspsp_error: "Banken konnten nicht geladen werden: #{inspect(reason)}"
        )
    end
  end

  defp maybe_load_aspsps(%{assigns: %{aspsps_loaded: true}} = socket), do: socket

  defp maybe_load_aspsps(socket) do
    if connected?(socket), do: load_aspsps(socket), else: socket
  end

  defp services(aspsps) do
    directory =
      Enum.map(BankDirectory.all(), &%{name: &1.name, country: "DE", aspsp: nil})

    # Banks with a FinTS PIN/TAN server from the bank info database.
    fints =
      FintsDirectory.banks()
      |> Enum.map(&%{name: &1.name, country: "DE", aspsp: nil, blz: &1.blz, city: &1.city})
      |> Enum.reject(fn entry -> Enum.any?(directory, &same_bank?(&1, entry)) end)

    fints_names = MapSet.new(fints, &BankDirectory.normalize_name(&1.name))

    providers =
      aspsps
      |> Enum.map(fn aspsp ->
        %{name: aspsp["name"] || "", country: aspsp["country"] || "DE", aspsp: aspsp}
      end)
      |> Enum.reject(&(&1.name == ""))
      |> Enum.uniq_by(&BankDirectory.normalize_name(&1.name))
      # A directory entry already covers the same bank (e.g. "DKB" and
      # "Deutsche Kreditbank (DKB)"); the ASPSP payload is resolved again by
      # name when the entry is selected.
      |> Enum.reject(fn entry -> Enum.any?(directory, &same_bank?(&1, entry)) end)
      |> Enum.reject(&MapSet.member?(fints_names, BankDirectory.normalize_name(&1.name)))

    # The banks with a dedicated connection stay on top of the long list.
    Enum.sort_by(directory, &String.downcase(&1.name)) ++
      Enum.sort_by(fints ++ providers, &String.downcase(&1.name))
  end

  defp same_bank?(left, right) do
    left_name = BankDirectory.normalize_name(left.name)
    right_name = BankDirectory.normalize_name(right.name)

    left_name != "" and right_name != "" and
      (String.contains?(left_name, right_name) or String.contains?(right_name, left_name))
  end

  defp filtered_services(services, search) do
    case BankDirectory.normalize_name(search) do
      "" ->
        services

      term ->
        Enum.filter(services, &String.contains?(BankDirectory.normalize_name(&1.name), term))
    end
  end

  ## Render helpers

  defp step_number(step) do
    {_step, _label, number} = Enum.find(@steps, &(elem(&1, 0) == step))
    number
  end

  defp step_done?(current, step), do: step_number(step) < step_number(current)

  defp protocol_id(protocol), do: protocol |> Atom.to_string()

  defp protocol_title(:psd2), do: "PSD2 (Enable Banking)"
  defp protocol_title(:trade_republic), do: "Trade Republic (Web-Login)"
  defp protocol_title(:hanseatic), do: "Hanseatic Bank (Web-Login)"
  defp protocol_title(:fints), do: "FinTS/HBCI"
  defp protocol_title(:offline), do: "Offline-Konto / Bargeld"

  defp protocol_description(:psd2),
    do: "Konten und Umsätze über die Freigabe im Browser. Zugangsdaten bleiben bei der Bank."

  defp protocol_description(:trade_republic),
    do: "Web-Login mit Telefonnummer und PIN, Freigabe per Trade-Republic-App."

  defp protocol_description(:hanseatic),
    do: "Web-Login mit Zugangsnummer und Passwort, Freigabe per App, SMS oder E-Mail."

  defp protocol_description(:fints),
    do: "Vorhandenes FinTS-Profil nutzen oder ein neues anlegen."

  defp protocol_description(:offline),
    do: "Konto ohne Bankzugang, zum Beispiel Bargeld oder ein manuell gepflegtes Konto."

  defp protocol_icon(:psd2), do: "hero-building-library"
  defp protocol_icon(:trade_republic), do: "hero-device-phone-mobile"
  defp protocol_icon(:hanseatic), do: "hero-credit-card"
  defp protocol_icon(:fints), do: "hero-key"
  defp protocol_icon(:offline), do: "hero-banknotes"

  defp provider_string(:trade_republic), do: "trade_republic"
  defp provider_string(:hanseatic), do: "hanseatic"
  defp provider_string(_protocol), do: nil

  # FinTS directory entries can share a name, so their id includes the BLZ.
  defp service_dom_id(%{blz: blz} = service) when is_binary(blz),
    do: "choose-service-" <> slug(service.name) <> "-" <> blz

  defp service_dom_id(service), do: "choose-service-" <> slug(service.name)

  defp slug(nil), do: "unknown"

  defp slug(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  defp account_type_options(current) do
    types = Account.account_types()

    if current in types or is_nil(current), do: types, else: [current | types]
  end

  defp format_iban(iban) when is_binary(iban) do
    iban
    |> String.replace(~r/(.{4})/, "\\1 ")
    |> String.trim()
  end

  defp decoupled_tan?(tan) do
    tan["zka_tan_name"] == "Decoupled" or
      String.contains?(to_string(tan["method_name"]), "App") or
      String.contains?(to_string(tan["text"]), "App")
  end

  defp challenge_text(nil), do: nil

  defp challenge_text(text) when is_binary(text) do
    text
    |> String.split("<html>")
    |> hd()
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={FinanceWeb.AccountLive} help_for={__MODULE__} wide>
      <.header>
        Kontoeinrichtung
        <:subtitle>Bank identifizieren, Zugang wählen und Konten verbinden</:subtitle>
        <:actions>
          <.link
            navigate={~p"/accounts"}
            id="connect-cancel"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Abbrechen
          </.link>
        </:actions>
      </.header>

      <ol id="connect-steps" class="mb-6 flex flex-wrap items-center gap-3 text-xs">
        <li :for={{step, label, number} <- @steps} class="flex items-center gap-3">
          <span class="flex items-center gap-2">
            <span class={[
              "grid size-6 place-items-center rounded-full border font-medium",
              step == @step && "border-primary bg-primary text-primary-content",
              step != @step && step_done?(@step, step) &&
                "border-success/40 bg-success/10 text-success",
              step != @step && !step_done?(@step, step) &&
                "border-base-300 text-base-content/50"
            ]}>
              {number}
            </span>
            <span class={[
              "font-medium",
              step == @step && "text-primary",
              step != @step && "text-base-content/60"
            ]}>
              {label}
            </span>
          </span>
          <.icon
            :if={step != :done}
            name="hero-chevron-right-mini"
            class="size-3 text-base-content/30"
          />
        </li>
      </ol>

      <section
        :if={@step == :bank}
        id="connect-bank"
        class="rounded-xl border border-base-300 bg-base-100 p-5"
      >
        <h2 class="text-sm font-medium">1. Bank identifizieren</h2>
        <p class="mt-1 text-xs text-base-content/60">
          Wähle die Bank über Bankleitzahl/IBAN oder aus der Dienstliste.
        </p>

        <div
          :if={@aspsp_error}
          class="mt-3 rounded-md border border-warning/40 bg-warning/5 p-3 text-xs"
        >
          {@aspsp_error}
        </div>

        <div role="tablist" class="mt-4 inline-flex rounded-md border border-base-300 p-0.5">
          <button
            type="button"
            id="mode-identifier"
            phx-click="switch_mode"
            phx-value-mode="identifier"
            class={[
              "rounded px-3 py-1 text-xs font-medium",
              @mode == "identifier" && "bg-primary text-primary-content",
              @mode != "identifier" && "text-base-content/60 hover:text-base-content"
            ]}
          >
            Bankleitzahl oder IBAN
          </button>
          <button
            type="button"
            id="mode-list"
            phx-click="switch_mode"
            phx-value-mode="list"
            class={[
              "rounded px-3 py-1 text-xs font-medium",
              @mode == "list" && "bg-primary text-primary-content",
              @mode != "list" && "text-base-content/60 hover:text-base-content"
            ]}
          >
            Dienstliste
          </button>
        </div>

        <.form
          :if={@mode == "identifier"}
          for={%{}}
          as={:bank_setup}
          id="identifier-form"
          phx-submit="identify"
          class="mt-4 space-y-3"
        >
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Bankleitzahl oder IBAN</label>
              <input
                type="text"
                id="bank-identifier"
                name="identifier"
                value={@identifier}
                phx-hook="IbanFormat"
                placeholder="12030000 oder DE89 3704 0044 0532 0130 00"
                autocomplete="off"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
              />
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Bankname <span class="text-base-content/40">— wird bei bekannter BLZ ergänzt</span>
              </label>
              <input
                type="text"
                id="bank-name"
                name="bank_name"
                value={@bank_name}
                placeholder="z.B. Comdirect"
                autocomplete="off"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <p :if={@form_error} class="text-xs text-error">{@form_error}</p>

          <button
            type="submit"
            id="identify-bank"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Weiter
          </button>
        </.form>

        <div :if={@mode == "list"} class="mt-4">
          <%!-- LiveView only sends phx-change for inputs inside a form --%>
          <form id="bank-search-form" phx-change="filter_banks" phx-submit="filter_banks">
            <input
              type="search"
              id="bank-search"
              name="search"
              value={@bank_search}
              phx-debounce="150"
              placeholder="Nach Bank suchen (z. B. DKB, comdirect)"
              autocomplete="off"
              class="mb-3 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </form>

          <div class="max-h-80 overflow-y-auto rounded-md border border-base-300">
            <button
              :for={service <- Enum.take(filtered_services(@services, @bank_search), @service_limit)}
              type="button"
              id={service_dom_id(service)}
              phx-click="choose_service"
              phx-value-name={service.name}
              phx-value-country={service.country}
              phx-value-blz={service[:blz]}
              class="flex w-full items-center justify-between gap-3 border-b border-base-300 px-3 py-2 text-left text-sm last:border-b-0 hover:bg-base-200"
            >
              <span class="font-medium">{service.name}</span>
              <span class="text-xs text-base-content/50">{service[:city] || service.country}</span>
            </button>
            <p
              :if={filtered_services(@services, @bank_search) == []}
              class="px-3 py-6 text-center text-sm text-base-content/60"
            >
              Keine Bank gefunden.
            </p>
            <p
              :if={length(filtered_services(@services, @bank_search)) > @service_limit}
              id="more-services"
              class="px-3 py-3 text-center text-xs text-base-content/60"
            >
              Weitere Banken gefunden. Bitte die Suche eingrenzen.
            </p>
          </div>
        </div>

        <p class="mt-5 border-t border-base-300 pt-4 text-xs text-base-content/60">
          Kein Bankzugang, zum Beispiel Bargeld oder eine Kreditkarte, deren Umsätze du per Datei
          importierst?
          <button
            type="button"
            id="offline-without-bank"
            phx-click="offline_without_bank"
            class="cursor-pointer font-medium text-primary hover:underline"
          >
            Offline-Konto ohne Bank anlegen
          </button>
        </p>
      </section>

      <section
        :if={@step == :protocol}
        id="connect-protocol"
        class="rounded-xl border border-base-300 bg-base-100 p-5"
      >
        <h2 class="text-sm font-medium">2. Verbindungsverfahren</h2>
        <p class="mt-1 text-xs text-base-content/60">
          Wähle, wie die App auf die Konten zugreifen soll.
        </p>

        <div class="mt-3 rounded-md border border-base-300 bg-base-200/40 p-3 text-sm">
          <span class="font-medium">{@bank.name}</span>
          <span :if={@bank.blz} class="ml-2 text-xs text-base-content/60">BLZ {@bank.blz}</span>
          <span :if={@bank.iban} class="mt-1 block font-mono text-xs text-base-content/60">
            {format_iban(@bank.iban)}
          </span>
        </div>

        <p
          :if={@fints_profiles_error}
          class="mt-3 rounded-md border border-warning/40 bg-warning/5 p-3 text-xs"
        >
          {@fints_profiles_error}
        </p>

        <div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-2">
          <button
            :for={protocol <- @protocols}
            type="button"
            id={"protocol-" <> protocol_id(protocol)}
            phx-click="choose_protocol"
            phx-value-protocol={protocol_id(protocol)}
            class="flex items-start gap-3 rounded-lg border border-base-300 bg-base-100 p-4 text-left hover:border-primary/50 hover:bg-primary/5"
          >
            <.icon name={protocol_icon(protocol)} class="mt-0.5 size-5 text-base-content/50" />
            <span>
              <span class="block text-sm font-medium">{protocol_title(protocol)}</span>
              <span class="mt-1 block text-xs text-base-content/60">
                {protocol_description(protocol)}
              </span>
            </span>
          </button>
        </div>

        <p
          :if={@protocols == [:offline]}
          class="mt-3 rounded-md border border-base-300 bg-base-200/40 p-3 text-xs text-base-content/60"
        >
          Für diese Bank ist kein automatischer Zugang hinterlegt. Du kannst ein Offline-Konto
          anlegen.
        </p>

        <div class="mt-4">
          <button
            type="button"
            id="connect-back"
            phx-click="back"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Zurück
          </button>
        </div>
      </section>

      <section
        :if={@step == :credentials}
        id="connect-credentials"
        class="rounded-xl border border-base-300 bg-base-100 p-5"
      >
        <h2 class="text-sm font-medium">3. Zugang</h2>
        <p class="mt-1 text-xs text-base-content/60">
          {protocol_title(@protocol)}<span :if={@bank.name}> · {@bank.name}</span>
        </p>

        <div :if={@protocol == :psd2} class="mt-4 space-y-3">
          <p class="text-sm">
            Du wirst zu Enable Banking weitergeleitet und gibst die Freigabe bei deiner Bank.
            Zugangsdaten werden nicht in der App gespeichert.
          </p>
          <button
            type="button"
            id="start-psd2"
            phx-click="start_psd2"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Weiter zur Bankfreigabe
          </button>
        </div>

        <div :if={@protocol == :fints} class="mt-4 space-y-3">
          <p
            :if={@fints_profiles_error}
            class="rounded-md border border-warning/40 bg-warning/5 p-3 text-xs"
          >
            {@fints_profiles_error}
          </p>

          <div role="tablist" class="inline-flex rounded-md border border-base-300 p-0.5">
            <button
              type="button"
              id="fints-mode-existing"
              phx-click="fints_mode"
              phx-value-mode="existing"
              disabled={@fints_profiles == []}
              class={[
                "rounded px-3 py-1 text-xs font-medium disabled:opacity-40",
                @fints_mode == :existing && "bg-primary text-primary-content",
                @fints_mode != :existing && "text-base-content/60 hover:text-base-content"
              ]}
            >
              Vorhandenes Profil
            </button>
            <button
              type="button"
              id="fints-mode-new"
              phx-click="fints_mode"
              phx-value-mode="new"
              class={[
                "rounded px-3 py-1 text-xs font-medium",
                @fints_mode == :new && "bg-primary text-primary-content",
                @fints_mode != :new && "text-base-content/60 hover:text-base-content"
              ]}
            >
              Neues Profil
            </button>
          </div>

          <div :if={@fints_mode == :existing} class="space-y-3">
            <p
              :if={@fints_profiles == []}
              class="rounded-md border border-base-300 bg-base-200/40 p-3 text-sm text-base-content/60"
            >
              Kein FinTS-Profil gefunden. Lege über „Neues Profil“ eine native
              FinTS-Verbindung an.
            </p>

            <div
              :if={@fints_profiles != []}
              class="divide-y divide-base-300 rounded-md border border-base-300"
            >
              <label
                :for={profile <- @fints_profiles}
                class="flex cursor-pointer items-center gap-3 px-3 py-2 text-sm hover:bg-base-200"
              >
                <input
                  type="radio"
                  name="fints_profile"
                  value={profile}
                  checked={profile == @fints_profile}
                  phx-click="select_fints_profile"
                  phx-value-profile={profile}
                  class="size-4"
                />
                <span class="font-medium">{profile}</span>
                <span :if={profile == @fints_profile} class="text-xs text-primary">ausgewählt</span>
              </label>
            </div>

            <p class="text-xs text-base-content/60">
              Native FinTS-Profile nutzen den Elixir-Client und <code>fints_states</code>.
              PIN und Freigabe werden beim Abruf abgefragt.
            </p>

            <button
              type="button"
              id="start-fints"
              phx-click="start_fints"
              disabled={is_nil(@fints_profile) or @sending}
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 disabled:opacity-50"
            >
              {if @sending, do: "Wird abgerufen …", else: "Profil verbinden"}
            </button>
          </div>

          <form
            :if={@fints_mode == :new}
            id="fints-profile-form"
            phx-change="fints_form_change"
            phx-submit="create_fints_profile"
            phx-debounce="200"
            class="space-y-3"
          >
            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label class="text-xs text-base-content/70">Profilname</label>
                <input
                  type="text"
                  id="fints-profile"
                  name="fints[profile]"
                  value={@fints_form["profile"]}
                  autocomplete="off"
                  required
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">Bankleitzahl</label>
                <input
                  type="text"
                  id="fints-bank-code"
                  name="fints[bank_code]"
                  value={@fints_form["bank_code"]}
                  inputmode="numeric"
                  autocomplete="off"
                  required
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">Anmeldename</label>
                <input
                  type="text"
                  id="fints-login"
                  name="fints[login]"
                  value={@fints_form["login"]}
                  autocomplete="username"
                  required
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">
                  Kunden-ID <span class="text-base-content/40">— meist leer</span>
                </label>
                <input
                  type="text"
                  id="fints-customer"
                  name="fints[customer]"
                  value={@fints_form["customer"]}
                  autocomplete="off"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">FinTS-URL</label>
                <input
                  type="url"
                  id="fints-server"
                  name="fints[server]"
                  value={@fints_form["server"]}
                  autocomplete="off"
                  required
                  placeholder="https://fints.example.de/fints"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
                />
              </div>
            </div>

            <p :if={@fints_form_error} class="text-xs text-error">{@fints_form_error}</p>

            <p class="text-xs text-base-content/60">
              Der native Client legt System-ID, BPD/UPD und Versionen in <code>fints_states</code>
              ab. PIN und TAN werden beim ersten Sync
              abgefragt und nicht gespeichert. Voraussetzung ist eine registrierte
              FinTS-Produkt-ID (<code>FINTS_PRODUCT_ID</code>). comdirect: die
              <strong>Haupt-BLZ aus dem Kundenbereich</strong>
              verwenden
              (oft <code>20041111</code>), nicht die BLZ des einzelnen Kontos.
            </p>

            <button
              type="submit"
              id="create-fints-profile"
              disabled={@sending}
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90 disabled:opacity-50"
            >
              {if @sending, do: "Einrichtung läuft …", else: "Profil anlegen und Konten abrufen"}
            </button>
          </form>
        </div>

        <.live_component
          :if={@broker_sync}
          module={FinanceWeb.BrokerSyncComponent}
          id={"connect-sync-" <> to_string(@broker_sync)}
          provider={@broker_sync}
          part={:accounts}
          current_scope={@current_scope}
        />

        <.form
          :if={@protocol == :offline}
          for={@account_form}
          id="offline-account-form"
          phx-change="validate_offline"
          phx-submit="save_offline"
          class="mt-4 space-y-3"
        >
          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Name</label>
              <input
                type="text"
                name={@account_form[:name].name}
                value={Phoenix.HTML.Form.normalize_value("text", @account_form[:name].value)}
                required
                placeholder="z.B. Bargeld"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
              <p
                :for={msg <- Enum.map(@account_form[:name].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">Kontoart</label>
              <select
                name={@account_form[:type].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— keine Angabe —</option>
                <option
                  :for={type <- account_type_options(@account_form[:type].value)}
                  value={type}
                  selected={to_string(type) == to_string(@account_form[:type].value)}
                >
                  {type}
                </option>
              </select>
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">
                IBAN <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@account_form[:iban].name}
                value={Phoenix.HTML.Form.normalize_value("text", @account_form[:iban].value)}
                placeholder="DE89 3704 0044 0532 0130 00"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 font-mono text-sm"
              />
              <p
                :for={msg <- Enum.map(@account_form[:iban].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Bank <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@account_form[:bank].name}
                value={Phoenix.HTML.Form.normalize_value("text", @account_form[:bank].value)}
                placeholder="z.B. Commerzbank"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Währung</label>
              <select
                name={@account_form[:currency].name}
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option
                  :for={currency <- @currencies}
                  value={currency}
                  selected={currency == to_string(@account_form[:currency].value)}
                >
                  {currency}
                </option>
              </select>
              <p
                :for={msg <- Enum.map(@account_form[:currency].errors, &translate_error/1)}
                class="mt-1 text-xs text-error"
              >
                {msg}
              </p>
            </div>
            <div>
              <label class="text-xs text-base-content/70">
                Icon <span class="text-base-content/40">— optional</span>
              </label>
              <input
                type="text"
                name={@account_form[:icon].name}
                value={Phoenix.HTML.Form.normalize_value("text", @account_form[:icon].value)}
                placeholder="hero-banknotes"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              />
            </div>
          </div>

          <button
            type="submit"
            id="save-offline"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Konto anlegen
          </button>
        </.form>

        <div class="mt-4">
          <button
            type="button"
            id="connect-back"
            phx-click="back"
            disabled={@sending}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200 disabled:opacity-50"
          >
            Zurück
          </button>
        </div>
      </section>

      <section
        :if={@step == :done}
        id="connect-done"
        class="rounded-xl border border-base-300 bg-base-100 p-5"
      >
        <div class="flex items-center gap-2 text-success">
          <.icon name="hero-check-circle-mini" class="size-5" />
          <h2 class="text-sm font-medium">Einrichtung abgeschlossen</h2>
        </div>
        <p class="mt-2 text-sm">{@done_bank} ist eingerichtet.</p>

        <ul
          :if={@accounts != []}
          class="mt-3 divide-y divide-base-300 rounded-md border border-base-300"
        >
          <li
            :for={account <- @accounts}
            class="flex items-center justify-between gap-3 px-3 py-2 text-sm"
          >
            <span>
              <span class="font-medium">{account.name}</span>
              <span :if={account.iban} class="ml-2 font-mono text-xs text-base-content/60">
                {format_iban(account.iban)}
              </span>
            </span>
            <span class="font-mono text-xs tabular-nums">
              {Format.amount(account.balance, account.currency)}
            </span>
          </li>
        </ul>

        <p :if={@accounts == []} class="mt-3 text-sm text-base-content/60">
          Die Konten werden beim ersten Abruf angelegt.
        </p>

        <div class="mt-4 flex flex-wrap gap-2">
          <.link
            navigate={~p"/accounts"}
            id="connect-to-accounts"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
          >
            Zu den Konten
          </.link>
          <.link
            navigate={~p"/depots"}
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Depots
          </.link>
          <button
            type="button"
            id="connect-restart"
            phx-click="restart"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
          >
            Weitere Bank verbinden
          </button>
        </div>
      </section>

      <div
        :if={@tan}
        id="fints-tan-dialog"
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

          <form id="fints-tan-form" phx-submit="submit_fints_tan" class="mt-4 space-y-3">
            <%!-- The FinTS login, readonly: shows which bank the PIN is for and lets
                 password managers pick the PIN saved for it. --%>
            <div :if={@tan["type"] == "password" and @tan["username"]}>
              <label class="block text-xs text-base-content/60" for="fints-tan-username">Anmeldename</label>
              <input
                id="fints-tan-username"
                type="text"
                value={@tan["username"]}
                autocomplete="username"
                readonly
                tabindex="-1"
                class={[input_class(), "cursor-default"]}
              />
            </div>
            <label class="block text-xs text-base-content/60" for="fints-tan-secret">
              {if @tan["type"] == "password", do: "PIN", else: "TAN"}
            </label>
            <input
              id="fints-tan-secret"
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
                phx-click="cancel_fints_tan"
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
