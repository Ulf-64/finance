defmodule FinanceWeb.PaymentsLive do
  @moduledoc """
  Payment outbox: SEPA credit transfers and internal transfers between own
  accounts are prepared as drafts, edited and sent one by one or together as a
  batch.

  Sending hands the drafts to the bank. PSD2 connections redirect to the bank's
  approval page; FinTS connections run in a Task and show a TAN/PIN
  dialog fed by `Finance.Banking.FinTSClient`. Nothing is executed without
  that approval.
  """

  use FinanceWeb, :live_view

  import FinanceWeb.PaymentComponents

  alias Finance.Payments
  alias Finance.Payments.PaymentOrder
  alias Finance.Payments.SmartPaste
  alias Finance.PaymentTemplates
  alias Finance.Recipients
  alias Finance.Settings

  # Sent orders per page; further pages load when the list end scrolls into view.
  @sent_page_size 25

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    settings = Settings.get_settings(scope)

    {:ok,
     socket
     |> stream_configure(:sent, dom_id: &"payment-order-#{&1.id}")
     |> assign(
       form: nil,
       editing: nil,
       confirm: nil,
       change: nil,
       form_mode: :transfer,
       target_options: [],
       tan: nil,
       tan_task: nil,
       vop: nil,
       vop_task: nil,
       sending: false,
       sent_limit: @sent_page_size,
       save_in_outbox: settings.save_in_outbox,
       payment_actions: payment_actions(settings.save_in_outbox)
     )
     |> assign(
       recipients: Recipients.list(scope),
       templates: PaymentTemplates.list(scope),
       targets: Payments.list_internal_accounts(scope)
     )
     |> load()}
  end

  @impl true
  def handle_params(%{"template" => id} = params, _uri, socket) do
    template = PaymentTemplates.get!(socket.assigns.current_scope, id)
    attrs = template_attrs(template, socket.assigns.accounts)

    if params["confirm"] == "1" do
      {:noreply, open_confirm(socket, attrs)}
    else
      {:noreply, open_form(socket, nil, attrs, :transfer)}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # Order of the submit buttons also decides which one the browser uses for
  # Enter; the first one is the default action.
  defp payment_actions(true), do: [:draft, :send]
  defp payment_actions(false), do: [:send, :draft]

  defp load(socket) do
    scope = socket.assigns.current_scope

    # Reloads as many sent orders as are already shown, so a status change
    # does not collapse the list the user scrolled through.
    limit = socket.assigns.sent_limit
    sent = Payments.list_sent_orders(scope, limit: limit)

    socket
    |> assign(
      drafts: Payments.list_drafts(scope),
      accounts: Payments.list_payable_accounts(scope),
      sent_any?: sent != [],
      sent_end?: length(sent) < limit
    )
    |> stream(:sent, sent, reset: true)
  end

  defp open_form(socket, editing, attrs, mode \\ nil) do
    changeset = Payments.change_order(editing || %PaymentOrder{}, attrs)

    mode =
      mode ||
        if(editing && PaymentOrder.internal?(editing), do: :internal, else: :transfer)

    assign(socket,
      editing: editing,
      form: to_form(changeset),
      confirm: nil,
      form_mode: mode,
      target_options: target_options(socket.assigns.targets, source_account_id(changeset))
    )
  end

  defp close_form(socket), do: assign(socket, form: nil, editing: nil, confirm: nil)

  defp change_form(order, params, action \\ nil) do
    order
    |> Payments.change_scheduled_order(params)
    |> Map.put(:action, action)
    |> to_form(as: :change)
  end

  defp open_confirm(socket, attrs) do
    order =
      %PaymentOrder{}
      |> Payments.change_order(attrs)
      |> Ecto.Changeset.apply_changes()

    assign(socket,
      form: nil,
      editing: nil,
      form_mode: :confirm,
      confirm: %{attrs: attrs, order: order}
    )
  end

  defp source_account_id(changeset), do: Ecto.Changeset.get_field(changeset, :account_id)

  # The source account cannot receive its own transfer.
  defp target_options(targets, source_id) do
    targets
    |> Enum.reject(&(&1.id == source_id))
    |> Enum.map(&{"#{&1.name} · #{&1.iban}", &1.id})
  end

  # The only payable account is preselected, the common case.
  defp template_attrs(template, accounts) do
    %{
      "account_id" => if(match?([_], accounts), do: hd(accounts).id),
      "payment_type" => template.payment_type,
      "creditor_name" => template.creditor_name,
      "creditor_iban" => template.creditor_iban,
      "creditor_bic" => template.creditor_bic,
      "amount" => template.amount,
      "remittance" => template.remittance
    }
  end

  @impl true
  def handle_event("load-more-sent", _params, %{assigns: %{sent_end?: true}} = socket),
    do: {:noreply, socket}

  def handle_event("load-more-sent", _params, socket) do
    offset = socket.assigns.sent_limit

    page =
      Payments.list_sent_orders(socket.assigns.current_scope,
        offset: offset,
        limit: @sent_page_size
      )

    {:noreply,
     socket
     |> assign(
       sent_limit: offset + length(page),
       sent_end?: length(page) < @sent_page_size
     )
     |> stream(:sent, page)}
  end

  def handle_event("new", _params, socket) do
    {:noreply, open_form(socket, nil, %{}, :transfer)}
  end

  def handle_event("new-internal", _params, socket) do
    {:noreply, open_form(socket, nil, %{"payment_type" => "INTERNAL"}, :internal)}
  end

  def handle_event("edit-draft", %{"id" => id}, socket) do
    draft = Payments.get_order!(socket.assigns.current_scope, id)
    {:noreply, open_form(socket, draft, %{})}
  end

  def handle_event("cancel", _params, socket), do: {:noreply, close_form(socket)}

  def handle_event("confirm-send", _params, socket) do
    case save_draft(socket.assigns.current_scope, nil, socket.assigns.confirm.attrs) do
      {:ok, draft} ->
        socket |> close_form() |> send_draft(draft)

      {:error, %Ecto.Changeset{} = changeset} ->
        socket =
          socket
          |> assign(:confirm, nil)
          |> assign(:form, to_form(changeset))
          |> assign(:form_mode, :transfer)

        {:noreply, socket}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> close_form() |> load()}
    end
  end

  def handle_event("confirm-edit", _params, socket) do
    {:noreply, open_form(socket, nil, socket.assigns.confirm.attrs, :transfer)}
  end

  def handle_event("use-template", %{"template_id" => ""}, socket), do: {:noreply, socket}

  def handle_event("use-template", %{"template_id" => id}, socket) do
    template = PaymentTemplates.get!(socket.assigns.current_scope, id)

    {:noreply,
     open_form(
       socket,
       socket.assigns.editing,
       template_attrs(template, socket.assigns.accounts),
       :transfer
     )}
  end

  # SmartPaste: the hook sends the clipboard text; recognised fields replace
  # the current values, everything else in the form stays. The BIC belongs to
  # the pasted IBAN, so an old one is cleared when the text has none.
  def handle_event("smart-paste", %{"text" => text}, socket) do
    case SmartPaste.parse(text) do
      {:ok, pasted} ->
        pasted = Map.put_new(pasted, "creditor_bic", "")
        attrs = Map.merge(socket.assigns.form.params, pasted)

        {:noreply,
         socket
         |> open_form(socket.assigns.editing, attrs, :transfer)
         |> put_flash(:info, "Bankverbindung aus der Zwischenablage übernommen.")}

      :error ->
        {:noreply,
         put_flash(socket, :error, "In der Zwischenablage wurde keine gültige IBAN gefunden.")}
    end
  end

  def handle_event("smart-paste-denied", _params, socket) do
    {:noreply,
     put_flash(
       socket,
       :error,
       "Kein Zugriff auf die Zwischenablage. Drücke ⌘V bzw. Strg+V, während kein Eingabefeld ausgewählt ist."
     )}
  end

  def handle_event("validate", %{"payment_order" => attrs}, socket) do
    attrs =
      if socket.assigns.form_mode == :internal do
        attrs
      else
        autofill_recipient(attrs, socket.assigns.recipients)
      end

    changeset =
      (socket.assigns.editing || %PaymentOrder{})
      |> Payments.change_order(attrs)
      |> Map.put(:action, :validate)

    {:noreply,
     assign(socket,
       form: to_form(changeset),
       target_options: target_options(socket.assigns.targets, source_account_id(changeset))
     )}
  end

  def handle_event("save", %{"payment_order" => attrs} = params, socket) do
    scope = socket.assigns.current_scope
    send_now? = params["intent"] == "send"

    case save_draft(scope, socket.assigns.editing, attrs) do
      {:ok, draft} when send_now? ->
        send_draft(socket, draft)

      {:ok, _draft} ->
        message =
          if socket.assigns.form_mode == :internal,
            do: "Umbuchung im Ausgangskorb gespeichert.",
            else: "Überweisung im Ausgangskorb gespeichert."

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> close_form()
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("delete-draft", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    draft = Payments.get_order!(scope, id)

    socket =
      case Payments.delete_draft(scope, draft) do
        {:ok, _} -> put_flash(socket, :info, "Entwurf gelöscht.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event("send-drafts", params, socket) do
    ids = Map.get(params, "ids", [])
    scope = socket.assigns.current_scope

    case drafts_provider(scope, ids) do
      :fints when length(ids) > 1 ->
        {:noreply, put_flash(socket, :error, error_message(:batch_not_supported))}

      :fints ->
        [id] = ids
        draft = Payments.get_order!(scope, id)
        start_fints_send(socket, [draft.id])

      _ ->
        send_orders_psd2(socket, ids)
    end
  end

  def handle_event("refresh", %{"id" => id}, socket) do
    order = Payments.get_order!(socket.assigns.current_scope, id)

    socket =
      case Payments.refresh(order) do
        {:ok, _order} -> put_flash(socket, :info, "Status aktualisiert.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event("cancel-payment", %{"id" => id}, socket) do
    order = Payments.get_order!(socket.assigns.current_scope, id)

    socket =
      case Payments.cancel(socket.assigns.current_scope, order) do
        {:ok, _order} -> put_flash(socket, :info, "Stornierung an die Bank gesendet.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event("edit-scheduled", %{"id" => id}, socket) do
    order = Payments.get_order!(socket.assigns.current_scope, id)
    {:noreply, assign(socket, change: %{order: order, form: change_form(order, %{})})}
  end

  def handle_event("validate-change", %{"change" => params}, socket) do
    %{order: order} = socket.assigns.change
    form = change_form(order, params, :validate)
    {:noreply, assign(socket, change: %{order: order, form: form})}
  end

  def handle_event("cancel-change", _params, socket) do
    {:noreply, assign(socket, change: nil)}
  end

  def handle_event("submit-change", %{"change" => params}, socket) do
    %{order: order} = socket.assigns.change
    scope = socket.assigns.current_scope

    case Ecto.Changeset.apply_action(Payments.change_scheduled_order(order, params), :update) do
      {:ok, _changed} ->
        socket = assign(socket, change: nil)

        start_fints_task(socket, :fints_change_result, fn opts ->
          Payments.change_scheduled_fints(scope, order.id, params, opts)
        end)

      {:error, _changeset} ->
        form = change_form(order, params, :validate)
        {:noreply, assign(socket, change: %{order: order, form: form})}
    end
  end

  def handle_event("delete-scheduled", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    start_fints_task(socket, :fints_delete_result, fn opts ->
      Payments.delete_scheduled_fints(scope, id, on_challenge: opts[:on_challenge])
    end)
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

  def handle_event("submit-vop", %{"decision" => decision}, socket) do
    if socket.assigns.vop_task do
      value = if decision == "accept", do: :accept, else: :reject
      send(socket.assigns.vop_task, {:vop_response, value})
    end

    {:noreply, assign(socket, vop: nil, vop_task: nil)}
  end

  def handle_event("cancel-vop", _params, socket) do
    if socket.assigns.vop_task do
      send(socket.assigns.vop_task, {:vop_response, :reject})
    end

    {:noreply, assign(socket, vop: nil, vop_task: nil)}
  end

  @impl true
  def handle_info({:tan_challenge, task_pid, challenge}, socket) do
    {:noreply, assign(socket, tan: challenge, tan_task: task_pid, sending: true)}
  end

  def handle_info({:vop_challenge, task_pid, challenge}, socket) do
    {:noreply, assign(socket, vop: challenge, vop_task: task_pid, sending: true)}
  end

  def handle_info({:fints_result, _task_pid, result}, socket) do
    socket =
      socket
      |> assign(tan: nil, tan_task: nil, vop: nil, vop_task: nil, sending: false)
      |> close_form()
      |> load()
      |> apply_fints_result(result)

    {:noreply, socket}
  end

  def handle_info({:fints_change_result, _task_pid, result}, socket) do
    socket =
      socket
      |> assign(tan: nil, tan_task: nil, vop: nil, vop_task: nil, sending: false)
      |> load()

    socket =
      case result do
        {:ok, _order} ->
          put_flash(socket, :info, "Terminüberweisung bei der Bank geändert.")

        {:error, %Ecto.Changeset{}} ->
          put_flash(socket, :error, "Die Änderung ist ungültig. Bitte prüfe die Eingaben.")

        {:error, reason} ->
          put_flash(socket, :error, error_message(reason))
      end

    {:noreply, socket}
  end

  def handle_info({:fints_delete_result, _task_pid, result}, socket) do
    socket =
      socket
      |> assign(tan: nil, tan_task: nil, vop: nil, vop_task: nil, sending: false)
      |> load()

    socket =
      case result do
        {:ok, _order} ->
          put_flash(socket, :info, "Terminüberweisung bei der Bank gelöscht.")

        {:error, reason} ->
          put_flash(socket, :error, error_message(reason))
      end

    {:noreply, socket}
  end

  # The task crash is logged by Task.Supervisor; the raw reason may contain
  # session data and is not shown in the browser.
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket) do
    if socket.assigns.sending do
      socket =
        socket
        |> assign(tan: nil, tan_task: nil, vop: nil, vop_task: nil, sending: false)
        |> put_flash(:error, "Die Bank-Kommunikation wurde abgebrochen.")
        |> load()

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  defp save_draft(scope, nil, attrs), do: Payments.create_draft(scope, attrs)
  defp save_draft(scope, draft, attrs), do: Payments.update_draft(scope, draft, attrs)

  defp send_draft(socket, draft) do
    scope = socket.assigns.current_scope

    case Payments.account_provider(scope, draft.account_id) do
      :fints -> start_fints_send(socket, [draft.id])
      _psd2 -> send_orders_psd2(socket, [draft.id])
    end
  end

  defp send_orders_psd2(socket, ids) do
    case Payments.send_orders(socket.assigns.current_scope, ids) do
      {:ok, [%PaymentOrder{authorization_url: url} | _]} when is_binary(url) ->
        {:noreply, redirect(socket, external: url)}

      {:ok, _orders} ->
        {:noreply,
         socket
         |> put_flash(:info, "An die Bank gesendet.")
         |> close_form()
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  defp drafts_provider(_scope, []), do: nil

  defp drafts_provider(scope, [id | _ids]) do
    draft = Payments.get_order!(scope, id)
    Payments.account_provider(scope, draft.account_id)
  end

  defp start_fints_send(socket, ids) do
    scope = socket.assigns.current_scope

    start_fints_task(socket, :fints_result, fn opts ->
      Payments.send_orders_fints(scope, ids, opts)
    end)
  end

  # Runs one bank job in a task. TAN and VoP prompts come back to this
  # LiveView as messages; the task waits for the answer. The result arrives
  # as `{result_tag, task_pid, result}`.
  defp start_fints_task(%{assigns: %{sending: true}} = socket, _result_tag, _work) do
    {:noreply, put_flash(socket, :error, "Es läuft bereits eine Freigabe.")}
  end

  defp start_fints_task(socket, result_tag, work) do
    live_view = self()

    case Task.Supervisor.start_child(Finance.TaskSupervisor, fn ->
           on_challenge = tan_prompt(live_view)
           on_vop = vop_prompt(live_view)
           result = work.(on_challenge: on_challenge, on_vop: on_vop)
           send(live_view, {result_tag, self(), result})
         end) do
      {:ok, pid} ->
        Process.monitor(pid)

        {:noreply,
         socket
         |> close_form()
         |> assign(sending: true, tan: nil, tan_task: nil, vop: nil, vop_task: nil)}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "FinTS-Prozess konnte nicht gestartet werden: #{inspect(reason)}")
         |> load()}
    end
  end

  # Callbacks for the bank job: they ask this LiveView and wait up to five
  # minutes for the answer.
  defp tan_prompt(live_view) do
    fn challenge ->
      send(live_view, {:tan_challenge, self(), challenge})

      receive do
        {:tan_response, secret} when is_binary(secret) -> secret
        {:tan_response, {:error, reason}} -> {:error, reason}
      after
        300_000 -> {:error, :tan_timeout}
      end
    end
  end

  defp vop_prompt(live_view) do
    fn challenge ->
      send(live_view, {:vop_challenge, self(), challenge})

      receive do
        {:vop_response, decision} when decision in [:accept, :reject] -> decision
      after
        300_000 -> :reject
      end
    end
  end

  defp apply_fints_result(socket, {:ok, [order]}) do
    case order.status do
      status when status in ["accepted", "sent", "pending"] ->
        put_flash(
          socket,
          :info,
          "An die Bank gesendet. Die Buchung wird gleich automatisch abgeglichen."
        )

      status when status in ["rejected", "error", "aborted", "revoked"] ->
        put_flash(
          socket,
          :error,
          "Die Bank hat die Überweisung abgelehnt (#{status_label(status)})."
        )

      status ->
        put_flash(socket, :info, "Status: #{status_label(status)}")
    end
  end

  defp apply_fints_result(socket, {:error, reason}) do
    put_flash(socket, :error, error_message(reason))
  end

  defp apply_fints_result(socket, _result), do: put_flash(socket, :info, "An die Bank gesendet.")

  defp error_message(:missing_account),
    do: "Bitte ein Konto auswählen, von dem überwiesen wird."

  defp error_message(:account_not_found), do: "Konto nicht gefunden."

  defp error_message(:missing_iban),
    do: "Das gewählte Konto hat keine IBAN und kann nicht als Auftraggeberkonto dienen."

  defp error_message(:no_bank_connection),
    do:
      "Für dieses Konto besteht keine aktive Bankverbindung. " <>
        "Überweisungen brauchen eine Verbindung unter „Konten“."

  defp error_message(:nothing_selected), do: "Bitte mindestens einen Entwurf auswählen."

  defp error_message(:missing_target_account),
    do: "Bitte ein Zielkonto für die Umbuchung auswählen."

  defp error_message(:target_account_not_found), do: "Zielkonto nicht gefunden."

  defp error_message(:same_account),
    do: "Zielkonto muss sich vom Auftraggeberkonto unterscheiden."

  defp error_message(:target_missing_iban),
    do: "Das Zielkonto hat keine IBAN und kann keine Umbuchung empfangen."

  defp error_message(:target_missing_owner),
    do:
      "Für das Zielkonto fehlt der Inhabername. Bitte ihn in den Konto-Einstellungen hinterlegen."

  defp error_message(:psd2_disabled),
    do: "PSD2 ist deaktiviert. Überweisungen laufen über FinTS."

  defp error_message(:not_a_psd2_connection),
    do: "Diese Verbindung läuft nicht über PSD2. Bitte den passenden Zahlungsweg verwenden."

  defp error_message(:not_a_fints_connection),
    do: "Diese Verbindung ist keine FinTS-Verbindung."

  defp error_message(:missing_fints_profile),
    do: "Der FinTS-Verbindung fehlt das Profil. Bitte die Verbindung neu synchronisieren."

  defp error_message(:batch_not_supported),
    do: "FinTS sendet Überweisungen einzeln. Bitte nur einen Entwurf auswählen."

  defp error_message(:missing_product_id),
    do: "FinTS-Produkt-ID fehlt (FINTS_PRODUCT_ID)."

  defp error_message(:tan_timeout),
    do: "Zeitüberschreitung bei der TAN-Eingabe. Bitte erneut senden."

  defp error_message(:user_cancelled), do: "Freigabe abgebrochen."

  defp error_message({:vop, _challenge}),
    do: "Namensabgleich erforderlich. Bitte den Empfänger prüfen und erneut senden."

  defp error_message({:vop_rejected, _challenge}),
    do: "Die Namensabweichung wurde nicht freigegeben."

  defp error_message({:bank, responses}) do
    detail =
      responses
      |> Enum.map(fn response ->
        [response.code, response.text] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
      end)
      |> Enum.join("; ")

    "Die Bank hat die Anfrage abgelehnt: #{detail}"
  end

  defp error_message({:invalid_amount, _amount}),
    do: "Ungültiger Betrag: erlaubt sind positive Beträge mit höchstens zwei Nachkommastellen."

  defp error_message(:instant_with_execution_date),
    do:
      "Echtzeitüberweisungen werden sofort ausgeführt und können nicht terminiert werden. Leere das Datum oder wähle SEPA-Überweisung."

  defp error_message({:missing_param, key}),
    do: "Pflichtfeld fehlt: #{key}"

  defp error_message(:not_a_draft),
    do: "Dieser Auftrag wurde bereits gesendet und kann nicht mehr geändert werden."

  defp error_message(:draft_not_found), do: "Entwurf nicht gefunden."

  defp error_message(:mixed_accounts),
    do: "Sammel-Senden geht nur für Entwürfe vom selben Auftraggeberkonto."

  defp error_message(:mixed_payment_types),
    do: "SEPA- und Instant-Überweisungen können nicht gemeinsam gesendet werden."

  defp error_message(:not_started), do: "Die Zahlung wurde noch nicht an die Bank gesendet."

  defp error_message(:already_final),
    do: "Diese Zahlung ist abgeschlossen und kann nicht mehr storniert werden."

  defp error_message(:unknown_state),
    do: "Die Zahlung ist unbekannt oder abgelaufen."

  defp error_message(:not_changeable),
    do: "Dieser Auftrag liegt nicht mehr als änderbare Terminüberweisung bei der Bank."

  defp error_message(:not_deletable),
    do: "Dieser Auftrag liegt nicht mehr als Terminüberweisung bei der Bank."

  defp error_message(:scheduled_not_found),
    do:
      "Die Bank führt diese Terminüberweisung nicht in ihrer Liste. " <>
        "Neu gesendete Aufträge erscheinen dort erst nach einigen Minuten; versuche es dann noch einmal. " <>
        "Sonst wurde sie vielleicht schon ausgeführt oder im Online-Banking gelöscht."

  defp error_message(:scheduled_ambiguous),
    do:
      "Bei der Bank liegen mehrere gleiche Terminüberweisungen. " <>
        "Bitte lösche die richtige im Online-Banking."

  defp error_message(:not_supported),
    do: "Deine Bank bietet das Löschen von Terminüberweisungen per FinTS nicht an."

  defp error_message({:tan_required, _challenge}),
    do: "Die Freigabe wurde nicht abgeschlossen."

  defp error_message(reason), do: "Zahlung fehlgeschlagen: #{inspect(reason)}"

  ## Status

  defp status_label("created"), do: "Angelegt"
  defp status_label("accepted"), do: "Angenommen"
  defp status_label("sent"), do: "Gesendet"
  defp status_label("sending"), do: "Wird gesendet"
  defp status_label("pending"), do: "In Bearbeitung"
  defp status_label("rejected"), do: "Abgelehnt"
  defp status_label("booked"), do: "Gebucht"
  defp status_label("error"), do: "Fehler"
  defp status_label("aborted"), do: "Abgebrochen"
  defp status_label("revoked"), do: "Storniert"
  defp status_label("RCVD"), do: "Eingereicht"
  defp status_label("PDNG"), do: "In Bearbeitung"
  defp status_label("ACPT"), do: "Angenommen"
  defp status_label("ACTC"), do: "Freigegeben"
  defp status_label("ACSP"), do: "Wird ausgeführt"
  defp status_label("ACCP"), do: "Bankgeprüft"
  defp status_label("ACCC"), do: "Ausgeführt"
  defp status_label("ACSC"), do: "Ausgeführt"
  defp status_label("ACWC"), do: "Ausgeführt (geändert)"
  defp status_label("ACWP"), do: "Angenommen"
  defp status_label("RJCT"), do: "Abgelehnt"
  defp status_label("CNCL"), do: "Storniert"
  defp status_label("failed"), do: "Fehlgeschlagen"
  defp status_label(other), do: other

  defp status_class(order) do
    cond do
      PaymentOrder.failed?(order) or
          order.status in ["failed", "rejected", "error", "aborted", "revoked"] ->
        "bg-error/10 text-error"

      PaymentOrder.accepted?(order) or order.status in ["accepted", "booked"] ->
        "bg-success/10 text-success"

      true ->
        "bg-warning/10 text-warning"
    end
  end

  defp type_label("INST_SEPA"), do: "Instant"
  defp type_label("INST_INTERNAL"), do: "Instant-Umbuchung"
  defp type_label("INTERNAL"), do: "Umbuchung"
  defp type_label(_), do: "SEPA"

  defp internal_payment_type_options do
    [
      {"Umbuchung (Standard)", "INTERNAL"},
      {"Umbuchung Instant (Sofortüberweisung)", "INST_INTERNAL"}
    ]
  end

  # Internal transfers are shown by their target account, not by the account
  # holder name the bank receives (§8.4.1).
  defp display_name(%PaymentOrder{} = order) do
    cond do
      not PaymentOrder.internal?(order) -> order.creditor_name
      match?(%{name: _}, order.target_account) -> "Umbuchung auf #{order.target_account.name}"
      true -> "Umbuchung"
    end
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp account_label(_accounts, nil), do: "—"

  defp account_label(accounts, account_id) do
    case Enum.find(accounts, &(&1.id == account_id)) do
      nil -> "—"
      account -> "#{account.name} · #{account.iban}"
    end
  end

  defp format_timestamp(nil), do: nil
  defp format_timestamp(timestamp), do: Calendar.strftime(timestamp, "%d.%m.%Y %H:%M")

  defp drafts_total(drafts) do
    Enum.reduce(drafts, Decimal.new(0), &Decimal.add(&2, &1.amount || 0))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__}>
      <.header>
        Zahlungen
        <:subtitle>
          SEPA-Überweisungen per TAN (FinTS)
        </:subtitle>
        <:actions>
          <div class="flex items-center gap-2">
            <.print_button />
            <button
              :if={@accounts != []}
              id="new-payment"
              type="button"
              phx-click="new"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
            >
              + Überweisung
            </button>
            <button
              :if={@accounts != [] and @targets != []}
              id="new-internal-transfer"
              type="button"
              phx-click="new-internal"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium transition hover:bg-base-200"
            >
              + Umbuchung
            </button>
          </div>
        </:actions>
      </.header>

      <.payment_tabs active={:outbox} />

      <div
        :if={@accounts == []}
        id="payments-no-account"
        class="mb-6 rounded-lg border border-base-300 bg-base-200/40 p-4 text-sm"
      >
        <.icon name="hero-information-circle" class="size-4 align-text-bottom text-base-content/60" />
        Für Überweisungen brauchst du ein Konto mit aktiver FinTS-Bankverbindung
        und IBAN.
        Importierte Konten ohne Bankverbindung können nicht als Auftraggeberkonto dienen.
        <.link navigate={~p"/accounts"} class="font-medium text-primary hover:underline">
          Verbindung herstellen
        </.link>
      </div>

      <div
        :if={@change}
        id="scheduled-change"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-1 text-sm font-medium">Terminüberweisung ändern</h2>
        <p class="mb-3 text-xs text-base-content/60">
          An {@change.order.creditor_name} · <span class="font-mono">{@change.order.creditor_iban}</span>.
          Den Empfänger kannst du nicht ändern; lösche dafür die Überweisung und lege sie neu an.
        </p>

        <.form
          for={@change.form}
          id="scheduled-change-form"
          phx-change="validate-change"
          phx-submit="submit-change"
        >
          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@change.form[:amount]}
              type="number"
              label="Betrag (€)"
              step="0.01"
              min="0.01"
              class={input_class() <> " tabular-nums"}
              required
            />
            <.input
              field={@change.form[:requested_execution_date]}
              type="date"
              label="Ausführung am"
              required
            />
          </div>

          <.input
            field={@change.form[:remittance]}
            label="Verwendungszweck"
            maxlength="140"
            required
          />

          <div class="mt-3 flex flex-wrap gap-2">
            <button
              id="scheduled-change-submit"
              type="submit"
              disabled={@sending}
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90 disabled:opacity-50"
            >
              Zur Bankfreigabe
            </button>
            <button
              id="scheduled-change-cancel"
              type="button"
              phx-click="cancel-change"
              class="rounded-md px-3 py-1.5 text-sm text-base-content/70 transition hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <div
        :if={@confirm}
        id="payment-confirm"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <h2 class="mb-3 text-sm font-medium">Überweisung bestätigen</h2>

        <dl class="grid grid-cols-1 gap-x-4 gap-y-2 text-sm sm:grid-cols-2">
          <div>
            <dt class="text-xs text-base-content/60">Auftraggeberkonto</dt>
            <dd>{account_label(@accounts, @confirm.order.account_id)}</dd>
          </div>
          <div>
            <dt class="text-xs text-base-content/60">Empfänger</dt>
            <dd>{@confirm.order.creditor_name}</dd>
          </div>
          <div>
            <dt class="text-xs text-base-content/60">IBAN</dt>
            <dd class="font-mono">{@confirm.order.creditor_iban}</dd>
          </div>
          <div>
            <dt class="text-xs text-base-content/60">Betrag</dt>
            <dd class="font-mono tabular-nums">{Format.amount(@confirm.order.amount)}</dd>
          </div>
          <div>
            <dt class="text-xs text-base-content/60">Verwendungszweck</dt>
            <dd>{@confirm.order.remittance || "—"}</dd>
          </div>
          <div :if={@confirm.order.requested_execution_date}>
            <dt class="text-xs text-base-content/60">Ausführung am</dt>
            <dd>{format_date(@confirm.order.requested_execution_date)}</dd>
          </div>
        </dl>

        <div class="mt-4 flex flex-wrap gap-2">
          <button
            id="confirm-send"
            type="button"
            phx-click="confirm-send"
            class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
          >
            Jetzt zur Bankfreigabe
          </button>
          <button
            id="confirm-edit"
            type="button"
            phx-click="confirm-edit"
            class="rounded-md border border-base-300 px-3 py-1.5 text-sm font-medium transition hover:bg-base-200"
          >
            Bearbeiten
          </button>
          <button
            type="button"
            phx-click="cancel"
            class="rounded-md px-3 py-1.5 text-sm text-base-content/70 transition hover:bg-base-200"
          >
            Abbrechen
          </button>
        </div>
      </div>

      <div
        :if={@form}
        id="payment-form"
        class="mb-6 rounded-lg border border-base-300 bg-base-100 p-4"
      >
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <h2 class="text-sm font-medium">
            {cond do
              not is_nil(@editing) and @form_mode == :internal -> "Umbuchung bearbeiten"
              not is_nil(@editing) -> "Entwurf bearbeiten"
              @form_mode == :internal -> "Neue Umbuchung"
              true -> "Neue Überweisung"
            end}
          </h2>
          <div class="flex flex-wrap items-center gap-2">
            <button
              :if={@form_mode == :transfer}
              id="smart-paste"
              type="button"
              phx-hook="SmartPaste"
              title="Bankverbindung, z. B. aus einer Rechnung, aus der Zwischenablage übernehmen (⌘V)"
              class="inline-flex items-center gap-1.5 rounded-md border border-base-300 px-3 py-1.5 text-sm transition hover:bg-base-200"
            >
              <.icon name="hero-clipboard-document" class="size-4" /> Einfügen aus Zwischenablage
            </button>
            <form
              :if={@templates != [] and @form_mode == :transfer}
              id="template-picker"
              phx-change="use-template"
            >
              <select
                name="template_id"
                class={input_class() <> " w-auto py-1.5"}
                aria-label="Vorlage übernehmen"
              >
                <option value="">Vorlage übernehmen …</option>
                <option :for={t <- @templates} value={t.id}>
                  {if t.group, do: "#{t.group.name} · "}{t.name}
                </option>
              </select>
            </form>
          </div>
        </div>

        <.form for={@form} id="payment-order-form" phx-change="validate" phx-submit="save">
          <.input
            field={@form[:account_id]}
            type="select"
            label="Auftraggeberkonto"
            prompt="— Konto wählen —"
            options={account_options(@accounts)}
          />

          <%= if @form_mode == :internal do %>
            <.input
              field={@form[:payment_type]}
              type="select"
              label="Art"
              options={internal_payment_type_options()}
            />
            <.input
              field={@form[:target_account_id]}
              type="select"
              label="Zielkonto"
              prompt="— Konto wählen —"
              options={@target_options}
              required
            />
          <% else %>
            <.creditor_fields form={@form} recipients={@recipients} />
          <% end %>

          <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
            <.input
              field={@form[:amount]}
              type="number"
              label="Betrag (€)"
              step="0.01"
              min="0.01"
              class={input_class() <> " tabular-nums"}
              required
            />
            <.input
              field={@form[:requested_execution_date]}
              type="date"
              label="Ausführung am (optional)"
            />
          </div>

          <.input field={@form[:remittance]} label="Verwendungszweck" maxlength="140" />

          <.input
            :if={@form_mode == :transfer}
            field={@form[:payment_type]}
            type="select"
            label="Art"
            options={payment_type_options()}
          />

          <p class="my-3 text-xs text-base-content/60">
            Im Ausgangskorb bleibt {if @form_mode == :internal,
              do: "die Umbuchung",
              else: "die Überweisung"} lokal, bis du sie sendest. Ausgeführt wird sie erst nach der Freigabe in deiner
            Banking-App; der Betrag wird vorher nicht reserviert.
          </p>

          <div class="flex flex-wrap gap-2">
            <button
              :for={action <- @payment_actions}
              id={if action == :draft, do: "save-draft", else: "send-now"}
              type="submit"
              name="intent"
              value={if action == :draft, do: "draft", else: "send"}
              disabled={action == :send and @sending}
              class={[
                "rounded-md px-3 py-1.5 text-sm font-medium transition",
                if(action == hd(@payment_actions),
                  do: "bg-primary text-primary-content hover:opacity-90",
                  else: "border border-base-300 hover:bg-base-200"
                )
              ]}
            >
              {if action == :draft, do: "In den Ausgangskorb", else: "Sofort zur Bankfreigabe"}
            </button>
            <button
              type="button"
              phx-click="cancel"
              class="rounded-md px-3 py-1.5 text-sm text-base-content/70 transition hover:bg-base-200"
            >
              Abbrechen
            </button>
          </div>
        </.form>
      </div>

      <section :if={@drafts != []} id="outbox" class="mb-8">
        <form id="outbox-form" phx-submit="send-drafts">
          <div class="mb-2 flex flex-wrap items-baseline justify-between gap-2">
            <h2 class="text-sm font-medium">
              Ausgangskorb
              <span class="text-base-content/50">
                · {length(@drafts)} {if length(@drafts) == 1, do: "Entwurf", else: "Entwürfe"} · {Format.amount(
                  drafts_total(@drafts)
                )}
              </span>
            </h2>
            <button
              id="send-selected"
              type="submit"
              disabled={@sending}
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content transition hover:opacity-90"
            >
              Ausgewählte senden
            </button>
          </div>

          <div class="divide-y divide-base-300 rounded-lg border border-base-300 bg-base-100">
            <div
              :for={d <- @drafts}
              id={"draft-#{d.id}"}
              class="flex items-center gap-3 p-3 transition-colors hover:bg-base-200/50"
            >
              <label class="flex min-w-0 flex-1 cursor-pointer items-center gap-3">
                <input
                  type="checkbox"
                  name="ids[]"
                  value={d.id}
                  checked
                  class="size-4 cursor-pointer rounded accent-[var(--accent)]"
                />
                <div class="min-w-0 flex-1">
                  <div class="truncate font-medium">{display_name(d)}</div>
                  <div class="truncate text-xs text-base-content/60">
                    <span class="font-mono">{d.creditor_iban}</span>
                    <span :if={d.remittance}>· {d.remittance}</span>
                  </div>
                  <div class="text-xs text-base-content/50">
                    {if d.account, do: d.account.name, else: "—"} · {type_label(d.payment_type)}
                    <span :if={d.requested_execution_date}>
                      · Ausführung {format_date(d.requested_execution_date)}
                    </span>
                  </div>
                </div>
                <div class="font-mono text-sm tabular-nums">{Format.amount(d.amount)}</div>
              </label>
              <div class="flex gap-1">
                <button
                  type="button"
                  phx-click="edit-draft"
                  phx-value-id={d.id}
                  title="Bearbeiten"
                  class="rounded p-1 text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
                >
                  <.icon name="hero-pencil-square" class="size-4" />
                </button>
                <button
                  type="button"
                  phx-click="delete-draft"
                  phx-value-id={d.id}
                  data-confirm="Entwurf löschen?"
                  title="Löschen"
                  class="rounded p-1 text-base-content/60 transition hover:bg-error/10 hover:text-error"
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </div>
            </div>
          </div>
          <p class="mt-2 text-xs text-base-content/60">
            Mehrere Entwürfe vom selben Konto werden als Sammelauftrag mit einer einzigen
            Freigabe gesendet.
          </p>
        </form>
      </section>

      <h2 :if={@sent_any?} class="mb-2 text-sm font-medium">Gesendet</h2>

      <div
        :if={not @sent_any? and @drafts == []}
        id="payments-empty"
        class="rounded-lg border border-base-300 bg-base-100 p-8 text-center text-base-content/60"
      >
        Noch keine Zahlungen. Überweisungen erscheinen hier mit ihrem jeweiligen Status.
      </div>

      <div
        id="payment-orders"
        class="space-y-3"
        phx-update="stream"
        phx-viewport-bottom={!@sent_end? && "load-more-sent"}
      >
        <div
          :for={{dom_id, o} <- @streams.sent}
          id={dom_id}
          class="rounded-lg border border-base-300 bg-base-100 p-4"
        >
          <div class="flex flex-wrap items-baseline justify-between gap-3">
            <div class="min-w-0">
              <div class="font-medium truncate">{display_name(o)}</div>
              <div class="mt-0.5 truncate font-mono text-xs text-base-content/60">
                {o.creditor_iban}
              </div>
              <div :if={o.remittance} class="mt-0.5 truncate text-xs text-base-content/60">
                {o.remittance}
              </div>
            </div>
            <div class="text-right">
              <div class="font-mono tabular-nums text-sm">{Format.amount(o.amount)}</div>
              <div class="mt-0.5 text-xs text-base-content/60">
                {format_timestamp(o.sent_at || o.inserted_at)}
              </div>
            </div>
          </div>

          <div class="mt-3 flex flex-wrap items-center gap-2">
            <span class={[
              "rounded-full px-2 py-0.5 text-xs font-medium",
              status_class(o)
            ]}>
              {status_label(o.status)}
            </span>
            <span
              :if={o.batch_id}
              class="rounded-full bg-base-200 px-2 py-0.5 text-xs text-base-content/70"
            >
              Sammelauftrag
            </span>
            <span class="text-xs text-base-content/60">
              {if o.account, do: o.account.name, else: "—"} · {type_label(o.payment_type)}
              <span :if={o.requested_execution_date}>
                · Ausführung {format_date(o.requested_execution_date)}
              </span>
            </span>

            <span class="ml-auto flex gap-2">
              <button
                :if={not PaymentOrder.final?(o) and o.provider != "fints"}
                type="button"
                phx-click="refresh"
                phx-value-id={o.id}
                class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200"
              >
                Status aktualisieren
              </button>
              <button
                :if={
                  not PaymentOrder.final?(o) and not is_nil(o.provider_payment_id) and
                    o.provider != "fints"
                }
                type="button"
                phx-click="cancel-payment"
                phx-value-id={o.id}
                data-confirm="Stornierung bei der Bank anfordern?"
                class="rounded-md border border-base-300 px-2 py-1 text-xs text-error hover:bg-error/10"
              >
                Stornieren
              </button>
              <button
                :if={Payments.scheduled_deletable?(o)}
                id={"edit-scheduled-#{o.id}"}
                type="button"
                phx-click="edit-scheduled"
                phx-value-id={o.id}
                disabled={@sending}
                class="rounded-md border border-base-300 px-2 py-1 text-xs hover:bg-base-200 disabled:opacity-50"
              >
                Ändern
              </button>
              <button
                :if={Payments.scheduled_deletable?(o)}
                id={"delete-scheduled-#{o.id}"}
                type="button"
                phx-click="delete-scheduled"
                phx-value-id={o.id}
                disabled={@sending}
                data-confirm="Terminüberweisung bei der Bank löschen? Dafür ist eine TAN-Freigabe nötig."
                class="rounded-md border border-base-300 px-2 py-1 text-xs text-error hover:bg-error/10 disabled:opacity-50"
              >
                Löschen
              </button>
            </span>
          </div>

          <p :if={o.status_reason} class="mt-2 text-xs text-base-content/60">
            {o.status_reason}
          </p>
        </div>
      </div>

      <div :if={not @sent_end?} class="flex justify-center pt-3">
        <button
          id="load-more-sent"
          type="button"
          phx-click="load-more-sent"
          class="rounded-md border border-base-300 px-3 py-1.5 text-sm transition hover:bg-base-200"
        >
          Weitere Zahlungen laden
        </button>
      </div>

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
          <p :if={@tan["text"]} class="mt-2 text-sm">{@tan["text"]}</p>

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
            <label class="block text-xs text-base-content/60" for="tan-secret">PIN/TAN</label>
            <input
              id="tan-secret"
              name="tan"
              type="password"
              autocomplete={
                if @tan["type"] == "password", do: "current-password", else: "one-time-code"
              }
              class={input_class()}
              autofocus
            />
            <p class="text-xs text-base-content/60">
              Bei Freigabe in der Banking-App kannst du das Feld leer lassen und bestätigen.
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

      <div
        :if={@vop}
        id="vop-dialog"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4"
      >
        <div class="w-full max-w-md rounded-lg border border-base-300 bg-base-100 p-5 shadow-xl">
          <h2 class="text-sm font-medium">Namensabgleich</h2>
          <p class="mt-2 text-sm">
            Die Bank kennt für diese IBAN einen anderen Namen. Bitte prüfe den Empfänger, bevor du
            die Zahlung freigibst.
          </p>

          <p :if={@vop["name"]} class="mt-3 text-sm">
            Name bei der Bank: <span class="font-medium">{@vop["name"]}</span>
          </p>
          <p :if={@vop["iban"]} class="mt-1 break-all font-mono text-xs text-base-content/60">
            {@vop["iban"]}
          </p>
          <p :if={@vop["text"]} class="mt-3 text-xs text-base-content/70">{@vop["text"]}</p>

          <form id="vop-form" phx-submit="submit-vop" class="mt-4 space-y-3">
            <input type="hidden" name="decision" value="accept" />
            <div class="flex flex-wrap gap-2">
              <button
                type="submit"
                class="rounded-md bg-error px-3 py-1.5 text-sm font-medium text-error-content"
              >
                Trotzdem freigeben
              </button>
              <button
                type="button"
                phx-click="cancel-vop"
                class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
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
