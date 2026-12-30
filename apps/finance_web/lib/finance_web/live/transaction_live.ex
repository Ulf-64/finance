defmodule FinanceWeb.TransactionLive do
  use FinanceWeb, :live_view

  alias Finance.AccountGroups
  alias Finance.Accounts
  alias Finance.SavedFilters
  alias Finance.Transaction
  alias Finance.Transactions
  alias FinanceWeb.MerchantIcon
  alias FinanceWeb.TransactionModal

  # Rows per load; further pages are fetched when the list end scrolls into view.
  @page_size 50

  # Events the row context menu may trigger (see the "context_menu" event).
  @context_menu_events ~w(set_group toggle_checked edit_transaction open_split
                          search_counterparty bulk_apply bulk_check clear_selection)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Transactions.subscribe(socket.assigns.current_scope)

    socket =
      socket
      |> assign(:pending_count, Transactions.count_pending(socket.assigns.current_scope))
      |> assign(:unchecked_count, Transactions.count_unchecked(socket.assigns.current_scope))
      |> assign(:groups, Finance.CategoryGroups.category_options(socket.assigns.current_scope))
      # Offered in the details column to extend an existing rule.
      |> assign(:rules, Transactions.list_rules(socket.assigns.current_scope))
      |> assign(:accounts, Accounts.list_accounts(socket.assigns.current_scope))
      |> assign(:account_groups, AccountGroups.group_options(socket.assigns.current_scope))
      |> assign(:review_bucket, Transactions.review_bucket(socket.assigns.current_scope))
      |> assign(:selection, MapSet.new())
      |> assign(:bulk_group_id, nil)
      |> assign(:splitting, nil)
      |> assign(:split_form, empty_split_form())
      |> assign(:split_error, nil)
      |> assign(:editing_note_id, nil)
      |> assign(:editing_tags_id, nil)
      # The booking shown in the details column; nil shows the placeholder.
      |> assign(:selected, nil)
      |> assign(:editing_transaction, nil)
      |> assign(:transaction_form, nil)
      |> assign(:bulk_split_count, 0)
      # Loaded once, not per row — the tile component looks merchants up in here.
      |> assign(:merchant_icons, Finance.Merchants.list(socket.assigns.current_scope))
      |> assign(:saved_filters, SavedFilters.list(socket.assigns.current_scope))
      |> assign(:saving_filter, false)
      |> assign(:saved_filter_error, nil)
      # Right-click menu: %{transaction, x, y, bulk_count} or nil.
      |> assign(:context_menu, nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filter = parse_filter(params)

    # Live updates are matched in memory, so the group's accounts are resolved once.
    group_account_ids =
      filter.account_group_id &&
        AccountGroups.account_ids(socket.assigns.current_scope, filter.account_group_id)

    {:noreply,
     socket
     |> assign(:filter, filter)
     |> assign(:group_account_ids, group_account_ids)
     |> assign(:context_menu, nil)
     |> load_first_page()}
  end

  @impl true
  def handle_info({:transaction_updated, transaction}, socket) do
    socket =
      socket
      |> assign(:pending_count, Transactions.count_pending(socket.assigns.current_scope))
      |> assign(:unchecked_count, Transactions.count_unchecked(socket.assigns.current_scope))
      |> assign(:review_bucket, Transactions.review_bucket(socket.assigns.current_scope))
      |> assign(:groups, Finance.CategoryGroups.category_options(socket.assigns.current_scope))

    # Rows beyond the loaded pages are left out; they arrive with "load_more".
    socket =
      if matches_filter?(transaction, socket.assigns.filter, socket.assigns.group_account_ids) and
           loaded?(transaction, socket.assigns) do
        stream_insert(socket, :transactions, transaction)
      else
        stream_delete(socket, :transactions, transaction)
      end

    socket =
      if selected?(socket.assigns, transaction.id),
        do: assign(socket, :selected, transaction),
        else: socket

    {:noreply, socket}
  end

  def handle_info({:transactions_imported, _count}, socket) do
    {:noreply, refresh_stream(socket)}
  end

  def handle_info({:transactions_bulk_updated, _count}, socket) do
    {:noreply, refresh_stream(socket)}
  end

  defp refresh_stream(socket) do
    socket
    |> load_first_page()
    |> reload_selected()
    |> assign(:pending_count, Transactions.count_pending(socket.assigns.current_scope))
    |> assign(:unchecked_count, Transactions.count_unchecked(socket.assigns.current_scope))
    |> assign(:review_bucket, Transactions.review_bucket(socket.assigns.current_scope))
    |> assign(:groups, Finance.CategoryGroups.category_options(socket.assigns.current_scope))
  end

  defp load_first_page(socket) do
    page = fetch_page(socket, nil)

    socket
    |> assign_currency(page, :reset)
    |> assign(:cursor, cursor(page, nil))
    |> assign(:end_of_list?, length(page) < @page_size)
    |> stream(:transactions, page, reset: true)
  end

  # Currency display follows the filter (SPECIFICATION.md §6.11.1): the
  # default currency comes from the selected account/group/category (or the
  # first account), and the sign is shown as soon as more than one currency is
  # in play. Amounts are never converted.
  defp assign_currency(socket, page, mode) do
    default = default_currency(socket)

    show? =
      show_currency?(socket, page, default) or
        (mode == :accumulate and socket.assigns[:show_currency?] == true)

    socket
    |> assign(:default_currency, default)
    |> assign(:show_currency?, show?)
  end

  defp default_currency(socket) do
    scope = socket.assigns.current_scope
    filter = socket.assigns.filter
    accounts = socket.assigns.accounts

    cond do
      is_integer(filter.account_id) ->
        case Enum.find(accounts, &(&1.id == filter.account_id)) do
          nil -> "EUR"
          account -> Finance.Money.default_currency(account.currency)
        end

      is_integer(filter.account_group_id) ->
        ids = socket.assigns.group_account_ids || []
        first_currency(Enum.filter(accounts, &(&1.id in ids)))

      is_integer(filter.group_id) ->
        Transactions.group_currency(scope, filter.group_id) || "EUR"

      true ->
        first_currency(accounts)
    end
  end

  defp first_currency([]), do: "EUR"

  defp first_currency([account | _]),
    do: Finance.Money.default_currency(account.currency)

  defp show_currency?(socket, page, default) do
    selected_multi? =
      socket.assigns.accounts
      |> selected_accounts(socket.assigns.filter, socket.assigns.group_account_ids)
      |> Enum.any?(&(length(&1.balances) > 1))

    selected_multi? or
      Enum.any?(page, &(Finance.Money.default_currency(&1.currency) != default))
  end

  defp selected_accounts(accounts, filter, group_account_ids) do
    cond do
      is_integer(filter.account_id) ->
        Enum.filter(accounts, &(&1.id == filter.account_id))

      is_integer(filter.account_group_id) ->
        Enum.filter(accounts, &(&1.id in (group_account_ids || [])))

      true ->
        accounts
    end
  end

  defp fetch_page(socket, before) do
    opts = filter_opts(socket.assigns.filter) ++ [before: before, limit: @page_size]
    Transactions.list_transactions(socket.assigns.current_scope, opts)
  end

  defp cursor([], previous), do: previous

  defp cursor(page, _previous) do
    last = List.last(page)
    {last.booking_date, last.split_key || last.id, last.id}
  end

  # A row belongs to the loaded window when it sorts at or before the cursor.
  defp loaded?(_transaction, %{end_of_list?: true}), do: true
  defp loaded?(_transaction, %{cursor: nil}), do: true

  defp loaded?(%{booking_date: date, split_key: split_key, id: id}, %{
         cursor: {cursor_date, cursor_key, cursor_id}
       }) do
    key = split_key || id

    case Date.compare(date, cursor_date) do
      :gt -> true
      :lt -> false
      :eq -> key > cursor_key or (key == cursor_key and id <= cursor_id)
    end
  end

  defp selected?(%{selected: %{id: id}}, id), do: true
  defp selected?(_assigns, _id), do: false

  # After a bulk change the selected booking may have changed or be gone
  # (e.g. a merged split part).
  defp reload_selected(%{assigns: %{selected: nil}} = socket), do: socket

  defp reload_selected(socket) do
    selected =
      try do
        Transactions.get_transaction!(socket.assigns.current_scope, socket.assigns.selected.id)
      rescue
        Ecto.NoResultsError -> nil
      end

    assign(socket, :selected, selected)
  end

  # Re-renders the given rows so their "selected" highlight follows the
  # details column; stream items only re-render when inserted again.
  defp restream(socket, transactions) do
    Enum.reduce(transactions, socket, fn
      nil, socket -> socket
      transaction, socket -> stream_insert(socket, :transactions, transaction)
    end)
  end

  @impl true
  def handle_event("load_more", _params, %{assigns: %{end_of_list?: true}} = socket),
    do: {:noreply, socket}

  def handle_event("load_more", _params, socket) do
    page = fetch_page(socket, socket.assigns.cursor)

    {:noreply,
     socket
     |> assign_currency(page, :accumulate)
     |> assign(:cursor, cursor(page, socket.assigns.cursor))
     |> assign(:end_of_list?, length(page) < @page_size)
     |> stream(:transactions, page)}
  end

  def handle_event("show_details", %{"id" => id}, socket) do
    previous = socket.assigns.selected
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(selected: transaction, editing_note_id: nil, editing_tags_id: nil)
     |> restream([previous, transaction])}
  end

  def handle_event("close_details", _params, socket) do
    previous = socket.assigns.selected

    {:noreply,
     socket
     |> assign(selected: nil, editing_note_id: nil, editing_tags_id: nil)
     |> restream([previous])}
  end

  def handle_event("set_group", %{"transaction_id" => id, "group_id" => group_id}, socket)
      when group_id != "" do
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)
    Transactions.set_group(socket.assigns.current_scope, transaction, group_id)
    {:noreply, socket}
  end

  def handle_event("set_group", _params, socket), do: {:noreply, socket}

  # The broadcast from `set_checked/3` updates the row (or drops it from the
  # "nur ungeprüfte" view) and the counter via handle_info.
  def handle_event("toggle_checked", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    transaction = Transactions.get_transaction!(scope, id)
    {:ok, _} = Transactions.set_checked(scope, transaction, not transaction.checked)
    {:noreply, socket}
  end

  # ── Transaction form (manual create / edit) ──────────────────────────────

  def handle_event("new_transaction", _params, socket) do
    account_id =
      case socket.assigns.filter.account_id do
        id when is_integer(id) -> id
        _ -> nil
      end

    transaction = %Transaction{
      booking_date: Date.utc_today(),
      status: "Gebucht",
      account_id: account_id
    }

    {:noreply,
     socket
     |> assign(:editing_transaction, :new)
     |> assign(:transaction_form, TransactionModal.build_form(transaction))}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> assign(:editing_transaction, transaction)
     |> assign(:transaction_form, TransactionModal.build_form(transaction))}
  end

  def handle_event("close_transaction_form", _params, socket) do
    {:noreply, assign(socket, editing_transaction: nil, transaction_form: nil)}
  end

  def handle_event("save_transaction", %{"transaction" => attrs}, socket) do
    scope = socket.assigns.current_scope

    case TransactionModal.save(scope, socket.assigns.editing_transaction, attrs) do
      {:ok, _transaction} ->
        {:noreply,
         socket
         |> assign(editing_transaction: nil, transaction_form: nil)
         |> refresh_stream()
         |> put_flash(:info, "Umsatz gespeichert.")}

      {:error, changeset} ->
        {:noreply, assign(socket, :transaction_form, to_form(changeset))}
    end
  end

  def handle_event("bulk_check", %{"checked" => checked}, socket) do
    ids = MapSet.to_list(socket.assigns.selection)
    checked? = checked == "true"
    {:ok, count} = Transactions.bulk_set_checked(socket.assigns.current_scope, ids, checked?)
    label = if checked?, do: "als geprüft", else: "als ungeprüft"

    {:noreply,
     socket
     |> assign(selection: MapSet.new(), bulk_group_id: nil, bulk_split_count: 0)
     |> put_flash(:info, "#{count} #{ngettext("Buchung", "Buchungen", count)} #{label} markiert.")}
  end

  def handle_event("filter", %{"filter" => params}, socket) do
    query_params =
      params
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()
      |> keep_all_scope(params, socket.assigns.filter)

    {:noreply, push_patch(socket, to: ~p"/transactions?#{query_params}")}
  end

  # "Suche nach …" from the row context menu or the details column. The
  # account (group) stays, everything else — dates included — is dropped so the
  # search covers the counterparty's whole history.
  def handle_event("search_counterparty", %{"name" => name}, socket) do
    case String.trim(name) do
      "" ->
        {:noreply, socket}

      name ->
        {:noreply, push_patch(socket, to: scoped_search_path(socket.assigns.filter, q: name))}
    end
  end

  # ── Row context menu ─────────────────────────────────────────────────────
  # The RowContextMenu hook sends the row and the pointer position. A row that
  # is part of a multi-row selection gets the bulk actions for the selection.
  def handle_event("open_context_menu", %{"id" => id, "x" => x, "y" => y}, socket) do
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)
    selection = socket.assigns.selection

    bulk_count =
      if MapSet.member?(selection, transaction.id), do: MapSet.size(selection), else: 1

    menu = %{transaction: transaction, x: pixel(x), y: pixel(y), bulk_count: bulk_count}
    {:noreply, assign(socket, :context_menu, menu)}
  end

  def handle_event("close_context_menu", %{"copied" => label}, socket) do
    {:noreply, socket |> assign(:context_menu, nil) |> put_flash(:info, "#{label} kopiert.")}
  end

  def handle_event("close_context_menu", _params, socket) do
    {:noreply, assign(socket, :context_menu, nil)}
  end

  # Menu entries reuse the existing events; the menu closes first.
  def handle_event("context_menu", %{"event" => event} = params, socket)
      when event in @context_menu_events do
    handle_event(event, Map.delete(params, "event"), assign(socket, :context_menu, nil))
  end

  def handle_event("clear_filter", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/transactions")}
  end

  def handle_event("open_save_filter", _params, socket) do
    {:noreply, assign(socket, saving_filter: true, saved_filter_error: nil)}
  end

  def handle_event("cancel_save_filter", _params, socket) do
    {:noreply, assign(socket, saving_filter: false, saved_filter_error: nil)}
  end

  def handle_event("save_filter", %{"saved_filter" => %{"name" => name}}, socket) do
    case SavedFilters.create(
           socket.assigns.current_scope,
           name,
           current_filter_params(socket.assigns.filter)
         ) do
      {:ok, _filter} ->
        {:noreply,
         socket
         |> put_flash(:info, "Filter gespeichert.")
         |> assign(:saving_filter, false)
         |> assign(:saved_filter_error, nil)
         |> assign(:saved_filters, SavedFilters.list(socket.assigns.current_scope))}

      {:error, changeset} ->
        {:noreply, assign(socket, :saved_filter_error, changeset_error(changeset))}
    end
  end

  def handle_event("delete_filter", %{"id" => id}, socket) do
    SavedFilters.delete(socket.assigns.current_scope, id)

    {:noreply,
     socket
     |> put_flash(:info, "Filter gelöscht.")
     |> assign(:saved_filters, SavedFilters.list(socket.assigns.current_scope))}
  end

  def handle_event("toggle_select", %{"id" => id}, socket) do
    id = String.to_integer(id)

    selection =
      if MapSet.member?(socket.assigns.selection, id) do
        MapSet.delete(socket.assigns.selection, id)
      else
        MapSet.put(socket.assigns.selection, id)
      end

    split_count =
      Transactions.count_split_transactions(
        socket.assigns.current_scope,
        MapSet.to_list(selection)
      )

    {:noreply,
     socket
     |> assign(:selection, selection)
     |> assign(:bulk_split_count, split_count)}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, assign(socket, selection: MapSet.new(), bulk_group_id: nil, bulk_split_count: 0)}
  end

  def handle_event("bulk_group_change", %{"bulk_group_id" => group_id}, socket) do
    {:noreply, assign(socket, :bulk_group_id, group_id)}
  end

  def handle_event("bulk_apply", %{"bulk_group_id" => gid}, socket)
      when gid not in [nil, ""] do
    ids = MapSet.to_list(socket.assigns.selection)

    case Transactions.bulk_set_group(socket.assigns.current_scope, ids, String.to_integer(gid)) do
      {:ok, {count, %{name: name}}} when count > 0 ->
        {:noreply,
         socket
         |> assign(selection: MapSet.new(), bulk_group_id: nil, bulk_split_count: 0)
         |> put_flash(:info, "#{count} Buchungen nach „#{name}“ verschoben.")}

      {:ok, {0, _}} ->
        {:noreply, socket}

      {:error, :group_not_found} ->
        {:noreply, put_flash(socket, :error, "Kategorie nicht gefunden.")}
    end
  end

  def handle_event("bulk_apply", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Bitte eine Kategorie wählen.")}

  # ── Split modal ──────────────────────────────────────────────────────────
  # "Betrag splitten": the entered amount becomes a part, the booking stays the
  # remainder. "Nächster Split" keeps the window open on the remainder.
  def handle_event("open_split", %{"id" => id}, socket) do
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)

    cond do
      Transaction.split_parent?(transaction) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Eine Splitbuchung wird über ihre Teile weiter aufgeteilt."
         )}

      Transactions.pending_status?(transaction.status) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Es können nur gebuchte Umsätze gesplittet werden. Bitte warten Sie, " <>
             "bis die Bank diesen vorgemerkten Umsatz gebucht hat."
         )}

      true ->
        {:noreply,
         socket
         |> assign(:splitting, transaction)
         |> assign(:split_form, split_form_for(transaction))
         |> assign(:split_error, nil)}
    end
  end

  def handle_event("close_split", _params, socket) do
    {:noreply, assign(socket, splitting: nil, split_form: empty_split_form(), split_error: nil)}
  end

  def handle_event("update_split", %{"split" => params}, socket) do
    {:noreply, assign(socket, :split_form, Map.merge(socket.assigns.split_form, params))}
  end

  def handle_event("update_split", _params, socket), do: {:noreply, socket}

  def handle_event("save_split", %{"split" => params}, socket) do
    form = Map.merge(socket.assigns.split_form, params)
    apply_split(socket, socket.assigns.splitting, form, "done")
  end

  def handle_event("save_split", _params, socket), do: {:noreply, socket}

  def handle_event("next_split", _params, socket) do
    apply_split(socket, socket.assigns.splitting, socket.assigns.split_form, "next")
  end

  def handle_event("split_vat", %{"rate" => rate}, socket) do
    transaction = socket.assigns.splitting

    case Integer.parse(rate) do
      {rate, ""} ->
        case Transactions.split_vat(transaction, rate) do
          {:ok, _remainder} ->
            {:noreply,
             socket
             |> assign(splitting: nil, split_form: empty_split_form(), split_error: nil)
             |> put_flash(:info, "#{rate} % USt abgetrennt.")}

          {:error, reason} ->
            {:noreply, assign(socket, split_error: split_error_label(reason))}
        end

      _ ->
        {:noreply, assign(socket, split_error: "Ungültiger Steuersatz.")}
    end
  end

  def handle_event("undo_split", %{"id" => id}, socket) do
    transaction = Transactions.get_transaction!(socket.assigns.current_scope, id)

    case Transactions.merge_split(transaction) do
      {:ok, _merged} ->
        {:noreply,
         put_flash(socket, :info, "Splitbuchung durch die ursprüngliche Buchung ersetzt.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Splitbuchung konnte nicht aufgehoben werden.")}
    end
  end

  # Opens the rule form on /rules with this booking's term appended to the
  # chosen rule, so the change is previewed before it is saved.
  def handle_event("extend_rule", %{"rule_id" => rule_id, "term" => term}, socket)
      when rule_id != "" do
    {:noreply, push_navigate(socket, to: ~p"/rules?#{%{extend: rule_id, term: term}}")}
  end

  def handle_event("extend_rule", _params, socket), do: {:noreply, socket}

  # ── Note and tag editors (details column) ────────────────────────────────
  # The details column sits outside the stream and re-renders on assign
  # changes; the row is re-inserted after a save so tag filters stay right.
  def handle_event("open_note_editor", %{"id" => id}, socket) do
    {:noreply, assign(socket, :editing_note_id, String.to_integer(id))}
  end

  def handle_event("cancel_note_editor", _params, socket) do
    {:noreply, assign(socket, :editing_note_id, nil)}
  end

  def handle_event("save_note", %{"transaction_id" => id, "notes" => notes}, socket) do
    case update_details(socket, id, %{notes: notes}) do
      {:ok, socket} ->
        {:noreply, assign(socket, :editing_note_id, nil)}

      :error ->
        {:noreply, put_flash(socket, :error, "Notiz konnte nicht gespeichert werden.")}
    end
  end

  def handle_event("open_tag_editor", %{"id" => id}, socket) do
    {:noreply, assign(socket, :editing_tags_id, String.to_integer(id))}
  end

  def handle_event("cancel_tag_editor", _params, socket) do
    {:noreply, assign(socket, :editing_tags_id, nil)}
  end

  def handle_event("save_tags", %{"transaction_id" => id, "tags" => tags}, socket) do
    case update_details(socket, id, %{tags: tags}) do
      {:ok, socket} ->
        {:noreply, assign(socket, :editing_tags_id, nil)}

      :error ->
        {:noreply, put_flash(socket, :error, "Tags konnten nicht gespeichert werden.")}
    end
  end

  defp update_details(socket, id, attrs) do
    scope = socket.assigns.current_scope
    transaction = Transactions.get_transaction!(scope, id)

    case Transactions.update_transaction(transaction, attrs) do
      {:ok, _updated} ->
        reloaded = Transactions.get_transaction!(scope, transaction.id)

        socket =
          if selected?(socket.assigns, reloaded.id),
            do: assign(socket, :selected, reloaded),
            else: socket

        {:ok, stream_insert(socket, :transactions, reloaded)}

      {:error, _changeset} ->
        :error
    end
  end

  defp apply_split(socket, transaction, form, action) do
    case parse_split_amount(form["amount"]) do
      :error ->
        {:noreply, assign(socket, split_error: "Bitte einen gültigen Betrag eingeben.")}

      {:ok, amount} ->
        cond do
          Decimal.equal?(amount, Decimal.new(0)) ->
            {:noreply, assign(socket, split_error: "Betrag sollte nicht Null sein.")}

          same_as_remainder?(amount, transaction.amount) ->
            # Nothing left to detach — closing avoids a zero remainder.
            {:noreply,
             socket
             |> assign(splitting: nil, split_form: empty_split_form(), split_error: nil)
             |> put_flash(:info, "Betrag entspricht dem Rest — keine Splitbuchung angelegt.")}

          true ->
            run_split(socket, transaction, form, action)
        end
    end
  end

  defp run_split(socket, transaction, form, action) do
    case Transactions.split_transaction(transaction, form) do
      {:ok, remainder} ->
        if action == "next" and remainder do
          {:noreply,
           socket
           |> assign(:splitting, remainder)
           |> assign(:split_form, split_form_for(remainder))
           |> assign(:split_error, nil)}
        else
          {:noreply,
           socket
           |> assign(splitting: nil, split_form: empty_split_form(), split_error: nil)
           |> put_flash(:info, "Splitbuchung gespeichert.")}
        end

      {:error, reason} ->
        {:noreply, assign(socket, split_error: split_error_label(reason))}
    end
  end

  defp empty_split_form do
    %{"payee" => "", "purpose" => "", "amount" => "", "group_id" => ""}
  end

  defp split_form_for(%Transaction{} = transaction) do
    %{
      "payee" => transaction.payee || transaction.payer || "",
      "purpose" => transaction.purpose || "",
      "amount" => "",
      "group_id" => if(transaction.group_id, do: to_string(transaction.group_id), else: "")
    }
  end

  defp parse_split_amount(value) when is_binary(value) do
    value = value |> String.trim() |> String.replace(",", ".")

    case Decimal.parse(value) do
      {amount, ""} -> {:ok, Decimal.abs(amount)}
      _ -> :error
    end
  end

  defp parse_split_amount(_), do: :error

  # ±0.01 tolerance: the amount already covers the whole rest.
  defp same_as_remainder?(amount, remainder) do
    difference = Decimal.abs(Decimal.sub(Decimal.abs(amount), Decimal.abs(remainder)))
    Decimal.compare(difference, Decimal.new("0.01")) != :gt
  end

  defp split_error_label(:pending_transaction),
    do: "Es können nur gebuchte Umsätze gesplittet werden."

  defp split_error_label(:split_parent),
    do: "Eine Splitbuchung wird über ihre Teile weiter aufgeteilt."

  defp split_error_label(:zero_amount), do: "Betrag sollte nicht Null sein."

  defp split_error_label(:invalid_amount), do: "Bitte einen gültigen Betrag eingeben."

  defp split_error_label(:amount_exceeds_remainder),
    do: "Betrag darf den verbleibenden Rest nicht übersteigen."

  defp split_error_label(:nothing_to_split), do: "Bei diesem Betrag fällt keine Umsatzsteuer an."

  defp split_error_label(:invalid_rate), do: "Ungültiger Steuersatz."

  defp split_error_label(:group_not_found), do: "Kategorie nicht gefunden."

  defp split_error_label(other), do: "Splitbuchung fehlgeschlagen: #{inspect(other)}"

  # Without an explicit range the list is scoped to the current month — the full
  # history makes the default view unusable once a few years are imported.
  #
  # `date_scope` records *why* the current range is what it is, which the UI and
  # the form round-trip both need:
  #
  #   :month    — the implicit default
  #   :explicit — the user picked at least one bound
  #   :all      — the user asked for the whole history (`?all=1`)
  #   :search   — widened because a search term is present
  #
  # A boolean wouldn't do: `:search` and `:all` both mean "no date restriction",
  # but only `:all` may survive the next form change. Conflating them would keep
  # the history open after the search box is cleared.
  defp parse_filter(params) do
    search = blank_to_nil(params["q"])
    {from_date, to_date, date_scope} = date_range(params, search)

    %{
      group_id: parse_group_filter(params["group_id"]),
      account_id: parse_account_filter(params["account_id"]),
      from_date: from_date,
      to_date: to_date,
      search: search,
      tag: blank_to_nil(params["tag"]),
      unchecked: params["unchecked"] in ["1", "true"],
      account_group_id: parse_int(params["account_group_id"]),
      min_amount: parse_amount(params["min_amount"]),
      max_amount: parse_amount(params["max_amount"]),
      status: parse_status(params["status"]),
      date_scope: date_scope
    }
  end

  # Accepts German ("1.234,50") and plain ("1234.50") input; the sign is
  # ignored because the filter compares absolute amounts.
  defp parse_amount(value) do
    with s when is_binary(s) <- blank_to_nil(value),
         normalized =
           if(String.contains?(s, ","),
             do: s |> String.replace(".", "") |> String.replace(",", "."),
             else: s
           ),
         {d, ""} <- Decimal.parse(normalized) do
      Decimal.abs(d)
    else
      _ -> nil
    end
  end

  defp parse_status("booked"), do: :booked
  defp parse_status("pending"), do: :pending
  defp parse_status(_), do: nil

  defp date_range(params, search) do
    from = parse_date(params["from"])
    to = parse_date(params["to"])

    cond do
      # Explicit "show everything" wins even if a stale bound is still around.
      params["all"] not in [nil, ""] ->
        {from, to, :all}

      # A single hand-picked bound is honored as-is: forcing the missing end to
      # a month boundary would silently narrow what the user asked for. An
      # explicit range also wins over a search — the user asked for both.
      from != nil or to != nil ->
        {from, to, :explicit}

      # A search is a question about the whole history. Answering it from the
      # current month only would hide the very rows being looked for, and the
      # empty result would read as "not in my data" rather than "not this month".
      search != nil ->
        {nil, nil, :search}

      true ->
        {Date.beginning_of_month(today()), Date.end_of_month(today()), :month}
    end
  end

  defp today, do: Date.utc_today()

  # Echo a date back into the form only when the user put it there. See the
  # comment on the date inputs for why the implicit range must stay out.
  defp explicit_date(%{date_scope: :explicit} = filter, key),
    do: iso_date(Map.fetch!(filter, key))

  defp explicit_date(_filter, _key), do: ""

  # The filter form has no field for `all`, so narrowing by search or category
  # while "Alle Zeiträume" is active would silently snap back to the current
  # month. Carry the flag over as long as both date fields stay empty.
  defp keep_all_scope(query_params, submitted, filter) do
    if submitted["from"] in [nil, ""] and submitted["to"] in [nil, ""] and
         filter.date_scope == :all do
      Map.put(query_params, "all", "1")
    else
      query_params
    end
  end

  # `"none"` is the sentinel for "transactions without a category".
  defp parse_group_filter("none"), do: :none
  defp parse_group_filter(other), do: parse_int(other)

  # `"unassigned"` is the sentinel for "transactions without any account".
  # Numeric strings refer to a specific account id.
  defp parse_account_filter("unassigned"), do: :unassigned
  defp parse_account_filter(other), do: parse_int(other)

  # `date_scope` drives the UI, it isn't a query option.
  defp group_label(_groups, nil), do: "— Kategorie wählen —"

  defp group_label(groups, group_id) do
    Enum.find_value(groups, "— Kategorie wählen —", fn {label, id} ->
      id == group_id && label
    end)
  end

  defp filter_opts(filter), do: filter |> Map.delete(:date_scope) |> Enum.to_list()

  # URL params for the export link — uses the same names as the LiveView
  # filter form (`group_id`, `account_id`, `from`, `to`, `q`) so the controller
  # picks them up unchanged. Nil/blank values are dropped to keep the URL clean.
  defp export_params(filter) do
    [
      group_id: group_id_param(filter.group_id),
      account_id: account_id_param(filter.account_id),
      from: filter.from_date && Date.to_iso8601(filter.from_date),
      to: filter.to_date && Date.to_iso8601(filter.to_date),
      q: filter.search,
      tag: filter.tag,
      unchecked: unchecked_param(filter),
      account_group_id: filter.account_group_id,
      min_amount: amount_param(filter.min_amount),
      max_amount: amount_param(filter.max_amount),
      status: filter.status
    ]
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
  end

  defp export_formats do
    [
      {"csv", "CSV", "DKB-Layout"},
      {"xlsx", "Excel", ".xlsx"},
      {"ofx", "OFX", "Kontoauszug"},
      {"mt940", "MT940", "Kontoauszug"},
      {"camt053", "camt.053", "Kontoauszug"}
    ]
  end

  defp amount_param(nil), do: ""
  defp amount_param(%Decimal{} = d), do: Decimal.to_string(d, :normal)

  defp unchecked_param(%{unchecked: true}), do: "1"
  defp unchecked_param(_filter), do: nil

  defp group_id_param(:none), do: "none"
  defp group_id_param(id), do: id

  # /transactions with the given params, keeping the selected account or
  # account group; every other filter is dropped.
  defp scoped_search_path(filter, params) do
    query_params =
      [account_id: account_id_param(filter.account_id), account_group_id: filter.account_group_id]
      |> Kernel.++(params)
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    ~p"/transactions?#{query_params}"
  end

  # Bookings within ±10 % of this amount, over the whole history.
  defp similar_amount_path(filter, amount) do
    abs = Decimal.abs(amount)
    bound = fn factor -> abs |> Decimal.mult(factor) |> Decimal.round(2) |> amount_param() end

    scoped_search_path(filter,
      min_amount: bound.(Decimal.new("0.9")),
      max_amount: bound.(Decimal.new("1.1")),
      all: "1"
    )
  end

  defp pixel(value) when is_number(value), do: max(trunc(value), 0)
  defp pixel(_value), do: 0

  defp account_id_param(nil), do: nil
  defp account_id_param(:unassigned), do: "unassigned"
  defp account_id_param(id) when is_integer(id), do: id

  # Query params for a saved filter. The implicit month/search scopes are not
  # pinned to concrete dates: applying them later should use the then-current
  # default month / full-history search.
  defp current_filter_params(filter) do
    base = [
      group_id: group_id_param(filter.group_id),
      account_id: account_id_param(filter.account_id),
      q: filter.search,
      tag: filter.tag,
      unchecked: unchecked_param(filter),
      account_group_id: filter.account_group_id,
      min_amount: filter.min_amount,
      max_amount: filter.max_amount,
      status: filter.status
    ]

    base =
      case filter.date_scope do
        :explicit ->
          base ++
            [
              from: filter.from_date && Date.to_iso8601(filter.from_date),
              to: filter.to_date && Date.to_iso8601(filter.to_date)
            ]

        :all ->
          base ++ [all: "1"]

        _ ->
          base
      end

    base
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new(fn {key, value} -> {to_string(key), to_string(value)} end)
  end

  defp changeset_error(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {_field, {message, _opts}} -> message end)
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil

  defp blank_to_nil(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp parse_int(nil), do: nil
  defp parse_int(""), do: nil

  defp parse_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp matches_filter?(transaction, filter, group_account_ids) do
    match_group?(transaction, filter.group_id) and
      (group_account_ids == nil or transaction.account_id in group_account_ids) and
      match_amount?(transaction, filter.min_amount, filter.max_amount) and
      match_status?(transaction, filter.status) and
      match_account?(transaction, filter.account_id) and
      match_from?(transaction, filter.from_date) and
      match_to?(transaction, filter.to_date) and
      matches_search?(transaction, filter.search) and
      matches_tag?(transaction, filter.tag) and
      not (filter.unchecked and transaction.checked)
  end

  defp match_amount?(%{amount: nil}, min, max), do: min == nil and max == nil

  defp match_amount?(%{amount: amount}, min, max) do
    value = Decimal.abs(amount)

    (min == nil or Decimal.compare(value, min) != :lt) and
      (max == nil or Decimal.compare(value, max) != :gt)
  end

  defp match_status?(_t, nil), do: true
  defp match_status?(t, :pending), do: Transactions.pending_status?(t.status)
  defp match_status?(t, :booked), do: not Transactions.pending_status?(t.status)

  defp match_group?(_t, nil), do: true
  defp match_group?(t, :none), do: t.splitted != 1 and is_nil(t.group_id)
  defp match_group?(t, id), do: t.group_id == id

  defp match_account?(_t, nil), do: true
  defp match_account?(%{account_id: nil}, :unassigned), do: true
  defp match_account?(%{account_id: _}, :unassigned), do: false
  defp match_account?(t, id) when is_integer(id), do: t.account_id == id

  defp match_from?(_t, nil), do: true
  defp match_from?(%{booking_date: nil}, _), do: false
  defp match_from?(t, d), do: Date.compare(t.booking_date, d) != :lt

  defp match_to?(_t, nil), do: true
  defp match_to?(%{booking_date: nil}, _), do: false
  defp match_to?(t, d), do: Date.compare(t.booking_date, d) != :gt

  # The implicit current-month scope is the default view, not something the user
  # switched on, so it must not light up "Filter zurücksetzen".
  defp filter_active?(filter) do
    filter.group_id != nil or not is_nil(filter.search) or not is_nil(filter.tag) or
      filter.account_id != nil or filter.unchecked or filter.date_scope == :explicit or
      filter.account_group_id != nil or filter.min_amount != nil or filter.max_amount != nil or
      filter.status != nil
  end

  defp matches_tag?(_t, nil), do: true
  defp matches_tag?(%{tags: tags}, tag) when is_list(tags), do: tag in tags
  defp matches_tag?(_t, _tag), do: false

  # Dynamic data-confirm: warns when the bulk-apply overwrites split parts'
  # categories. Returns `nil` (= no confirm) otherwise.
  defp bulk_confirm_message(0), do: nil

  defp bulk_confirm_message(n) when n > 0 do
    "#{n} #{ngettext("Buchung ist", "Buchungen sind", n)} Teil einer Splitbuchung — alle Teile erhalten die gewählte Kategorie. Fortfahren?"
  end

  defp matches_search?(_t, nil), do: true

  defp matches_search?(t, term) when is_binary(term) do
    needle = String.downcase(term)
    Enum.any?([t.payee, t.payer, t.purpose], &haystack_contains?(&1, needle))
  end

  defp haystack_contains?(nil, _needle), do: false
  defp haystack_contains?(field, needle), do: String.contains?(String.downcase(field), needle)

  defp iso_date(nil), do: ""
  defp iso_date(%Date{} = d), do: Date.to_iso8601(d)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <p class="text-[13px] text-muted">{period_label(@filter)}</p>
          <h1 class="mt-0.5 text-3xl font-bold tracking-tight text-strong">Transaktionen</h1>
        </div>
        <div class="flex flex-wrap items-center gap-2 print:hidden">
          <.print_button />
          <.link id="matches-link" navigate={~p"/transactions/abgleich"} class={pill_class()}>
            <.icon name="hero-document-duplicate-mini" class="size-4" /> Abgleich
          </.link>
          <.link id="import-transactions" navigate={~p"/transactions/import"} class={pill_class()}>
            <.icon name="hero-arrow-up-tray-mini" class="size-4" /> Importieren
          </.link>
          <details
            id="export-menu"
            class="group relative"
            phx-click-away={JS.remove_attribute("open", to: "#export-menu")}
            phx-window-keydown={JS.remove_attribute("open", to: "#export-menu")}
            phx-key="Escape"
          >
            <summary class={[pill_class(), "list-none select-none [&::-webkit-details-marker]:hidden"]}>
              <.icon name="hero-arrow-down-tray-mini" class="size-4" /> Export
              <.icon
                name="hero-chevron-down-mini"
                class="size-4 opacity-60 transition-transform duration-200 group-open:rotate-180"
              />
            </summary>
            <div class="absolute right-0 z-30 mt-2 w-64 rounded-xl bg-[var(--bg-elevated)] p-1.5 shadow-xl ring-1 ring-[var(--border-faint)]">
              <p class="px-2.5 pb-1 pt-1.5 text-[11px] font-semibold text-muted">
                Aktuelle Auswahl exportieren
              </p>
              <.link
                :for={{format, label, hint} <- export_formats()}
                id={"export-#{format}"}
                href={~p"/transactions/export/#{format}?#{export_params(@filter)}"}
                target="_blank"
                rel="noopener"
                class="flex items-baseline justify-between gap-3 rounded-lg px-2.5 py-1.5 text-[13px] text-strong transition-colors hover:bg-[var(--bg-soft)]"
              >
                <span class="font-medium">{label}</span>
                <span class="text-xs text-muted">{hint}</span>
              </.link>
            </div>
          </details>
          <button
            type="button"
            id="new-transaction"
            phx-click="new_transaction"
            class={[
              "inline-flex items-center gap-1.5 rounded-full bg-[var(--accent)] px-4 py-1.5 text-[13px] font-medium",
              "text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] active:scale-[0.98]"
            ]}
          >
            <.icon name="hero-plus-mini" class="size-4" /> Umsatz hinzufügen
          </button>
        </div>
      </div>

      <div class="lg:grid lg:grid-cols-[minmax(0,1fr)_22rem] lg:items-start lg:gap-8">
        <div class="min-w-0 space-y-3">
          <form id="transaction-filter" phx-change="filter" class="space-y-2 print:hidden">
            <div class="flex flex-wrap items-center gap-2">
              <div class="relative min-w-[14rem] flex-1">
                <.icon
                  name="hero-magnifying-glass"
                  class="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted"
                />
                <input
                  type="search"
                  id="transaction-search"
                  name="filter[q]"
                  value={@filter.search || ""}
                  phx-debounce="300"
                  placeholder="Empfänger, Zahler oder Verwendungszweck"
                  aria-label="Buchungen durchsuchen"
                  class={[field_class(), "w-full pl-9"]}
                />
              </div>
              <select
                :if={@accounts != []}
                name="filter[account_id]"
                aria-label="Konto filtern"
                class={field_class()}
              >
                <option value="">Alle Konten</option>
                <option value="unassigned" selected={@filter.account_id == :unassigned}>
                  — ohne Konto —
                </option>
                <option :for={a <- @accounts} value={a.id} selected={@filter.account_id == a.id}>
                  {a.name}
                </option>
              </select>
              <select name="filter[group_id]" aria-label="Kategorie filtern" class={field_class()}>
                <option value="">Alle Kategorien</option>
                <option value="none" selected={@filter.group_id == :none}>
                  — ohne Kategorie —
                </option>
                <option :for={{label, id} <- @groups} value={id} selected={@filter.group_id == id}>
                  {label}
                </option>
              </select>
              <button
                type="button"
                id="toggle-more-filters"
                phx-click={JS.toggle_class("hidden", to: "#more-filters")}
                class={[
                  pill_class(),
                  more_filters_active?(@filter) && "text-[var(--accent)]!"
                ]}
              >
                <.icon name="hero-adjustments-horizontal-mini" class="size-4" /> Filter
              </button>
            </div>

            <div
              id="more-filters"
              class={[
                "grid grid-cols-2 gap-2 rounded-2xl bg-[var(--bg-elevated)] p-3 shadow-[var(--card-shadow)] sm:grid-cols-4",
                !more_filters_active?(@filter) && "hidden"
              ]}
            >
              <select
                :if={@account_groups != []}
                id="filter-account-group"
                name="filter[account_group_id]"
                aria-label="Kontogruppe filtern"
                class={field_class()}
              >
                <option value="">Alle Kontogruppen</option>
                <option
                  :for={{label, id} <- @account_groups}
                  value={id}
                  selected={@filter.account_group_id == id}
                >
                  {label}
                </option>
              </select>
              <input
                type="text"
                name="filter[tag]"
                value={@filter.tag || ""}
                phx-debounce="300"
                placeholder="Tag"
                aria-label="Tag filtern"
                class={field_class()}
              />
              <%!--
                Only an explicitly chosen range is echoed back into the inputs.
                Prefilling the implicit month default would make every phx-change
                submit it as if the user had picked it — a search could then never
                escape the current month, since the form posts all fields at once.
              --%>
              <input
                type="date"
                name="filter[from]"
                value={explicit_date(@filter, :from_date)}
                aria-label="Von Datum"
                class={field_class()}
              />
              <input
                type="date"
                name="filter[to]"
                value={explicit_date(@filter, :to_date)}
                aria-label="Bis Datum"
                class={field_class()}
              />
              <input
                type="text"
                inputmode="decimal"
                id="filter-min-amount"
                name="filter[min_amount]"
                value={amount_param(@filter.min_amount)}
                phx-debounce="400"
                placeholder="Betrag ab €"
                aria-label="Betrag ab"
                class={[field_class(), "tabular-nums"]}
              />
              <input
                type="text"
                inputmode="decimal"
                id="filter-max-amount"
                name="filter[max_amount]"
                value={amount_param(@filter.max_amount)}
                phx-debounce="400"
                placeholder="Betrag bis €"
                aria-label="Betrag bis"
                class={[field_class(), "tabular-nums"]}
              />
              <select
                id="filter-status"
                name="filter[status]"
                aria-label="Status filtern"
                class={field_class()}
              >
                <option value="">Gebucht &amp; vorgemerkt</option>
                <option value="booked" selected={@filter.status == :booked}>Nur gebucht</option>
                <option value="pending" selected={@filter.status == :pending}>Nur vorgemerkt</option>
              </select>
              <label class="inline-flex cursor-pointer items-center gap-2 px-1 text-[13px] text-strong">
                <input
                  type="checkbox"
                  id="filter-unchecked"
                  name="filter[unchecked]"
                  value="1"
                  checked={@filter.unchecked}
                  class="size-4 rounded border-[var(--border-strong)] accent-[var(--accent)]"
                /> Nur ungeprüfte
              </label>
            </div>
          </form>

          <div class="flex flex-wrap items-center gap-x-4 gap-y-1 px-1 text-xs text-muted print:hidden">
            <%!-- The month default isn't in the date inputs, so name it here. --%>
            <span :if={@filter.date_scope == :month} id="month-scope-hint">
              Zeitraum {Calendar.strftime(@filter.from_date, "%d.%m.%Y")} – {Calendar.strftime(
                @filter.to_date,
                "%d.%m.%Y"
              )}
            </span>
            <span :if={@filter.date_scope == :search} id="search-scope-hint">
              Suche über den gesamten Zeitraum
            </span>
            <.link
              :if={@filter.from_date != nil or @filter.to_date != nil}
              id="show-all-periods"
              patch={~p"/transactions?all=1"}
              class="text-[var(--accent)] hover:underline"
            >
              Alle Zeiträume
            </.link>
            <.link
              :if={@unchecked_count > 0 and not @filter.unchecked}
              id="unchecked-count"
              patch={~p"/transactions?all=1&unchecked=1"}
              class="hover:text-strong"
            >
              <span class="tabular-nums">{@unchecked_count}</span> ungeprüft
            </.link>
            <button
              :if={filter_active?(@filter)}
              type="button"
              phx-click="clear_filter"
              class="text-[var(--accent)] hover:underline"
            >
              Filter zurücksetzen
            </button>
          </div>

          <div
            id="saved-filters"
            class="flex flex-wrap items-center gap-1.5 px-1 text-xs print:hidden"
          >
            <span
              :for={saved <- @saved_filters}
              class="inline-flex items-center overflow-hidden rounded-full bg-[var(--bg-soft)] text-strong"
            >
              <.link
                id={"saved-filter-#{saved.id}"}
                patch={~p"/transactions?#{saved.params}"}
                class="py-1 pl-3 pr-1.5 hover:text-[var(--accent)]"
              >
                {saved.name}
              </.link>
              <button
                type="button"
                id={"delete-saved-filter-#{saved.id}"}
                phx-click="delete_filter"
                phx-value-id={saved.id}
                data-confirm={"Filter „#{saved.name}“ löschen?"}
                class="py-1 pl-1 pr-2.5 text-muted hover:text-[var(--negative)]"
                aria-label="Filter löschen"
              >
                ×
              </button>
            </span>
            <button
              type="button"
              id="open-save-filter"
              phx-click="open_save_filter"
              class="rounded-full px-2 py-1 font-medium text-[var(--accent)] hover:bg-[var(--accent-soft)]"
            >
              + Filter speichern
            </button>
          </div>

          <div
            :if={@saving_filter}
            id="save-filter-form"
            class="rounded-2xl bg-[var(--bg-elevated)] p-3 shadow-[var(--card-shadow)]"
          >
            <form
              id="saved-filter-form"
              phx-submit="save_filter"
              class="flex flex-wrap items-center gap-2"
            >
              <input
                type="text"
                id="saved-filter-name"
                name="saved_filter[name]"
                required
                maxlength="60"
                placeholder="Name, z. B. Lebensmittel im Januar"
                class={[field_class(), "flex-1"]}
              />
              <button
                type="submit"
                class="rounded-full bg-[var(--accent)] px-4 py-1.5 text-[13px] font-medium text-[var(--accent-fg)] hover:bg-[var(--accent-hover)]"
              >
                Speichern
              </button>
              <button type="button" phx-click="cancel_save_filter" class={pill_class()}>
                Abbrechen
              </button>
            </form>
            <p :if={@saved_filter_error} class="mt-2 text-xs text-[var(--negative)]">
              {@saved_filter_error}
            </p>
          </div>

          <div
            :if={MapSet.size(@selection) > 0}
            id="bulk-action-bar"
            class={[
              "sticky top-16 z-20 flex flex-wrap items-center gap-2 rounded-2xl p-3 lg:top-4",
              "bg-[var(--bg-elevated)] shadow-lg ring-1 ring-[var(--accent-ring)]"
            ]}
          >
            <span class="px-1 text-[13px] font-medium text-strong">
              {MapSet.size(@selection)} {ngettext("Buchung", "Buchungen", MapSet.size(@selection))} ausgewählt
            </span>
            <form
              id="bulk-apply-form"
              phx-change="bulk_group_change"
              phx-submit="bulk_apply"
              class="flex flex-wrap items-center gap-2"
            >
              <select name="bulk_group_id" aria-label="Zielkategorie wählen" class={field_class()}>
                <option value="">— Kategorie wählen —</option>
                <option
                  :for={{label, id} <- @groups}
                  value={id}
                  selected={@bulk_group_id == to_string(id)}
                >
                  {label}
                </option>
              </select>
              <button
                type="submit"
                disabled={@bulk_group_id in [nil, ""]}
                data-confirm={bulk_confirm_message(@bulk_split_count)}
                class="rounded-full bg-[var(--accent)] px-4 py-1.5 text-[13px] font-medium text-[var(--accent-fg)] disabled:cursor-not-allowed disabled:opacity-40"
              >
                Übernehmen
              </button>
            </form>
            <button
              type="button"
              id="bulk-check"
              phx-click="bulk_check"
              phx-value-checked="true"
              class={pill_class()}
            >
              <.icon name="hero-check-circle-mini" class="size-4 text-[var(--positive)]" /> Geprüft
            </button>
            <button
              type="button"
              id="bulk-uncheck"
              phx-click="bulk_check"
              phx-value-checked="false"
              class={pill_class()}
            >
              Ungeprüft
            </button>
            <button
              type="button"
              phx-click="clear_selection"
              class="ml-auto px-1 text-xs text-[var(--accent)] hover:underline"
            >
              Auswahl aufheben
            </button>
          </div>

          <%!-- Bookings without a category: freshly imported ones the background
                classification hasn't reached yet, or ones cleared by hand. The
                click filters on them across all periods. --%>
          <.link
            :if={@pending_count > 0}
            id="uncategorized-banner"
            patch={~p"/transactions?group_id=none&all=1"}
            class={hint_class()}
          >
            <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-[var(--accent-soft)] text-[var(--accent)]">
              <.icon name="hero-tag" class="size-4" />
            </span>
            <span class="flex-1">
              {@pending_count} {ngettext("Buchung", "Buchungen", @pending_count)} ohne Kategorie
            </span>
            <span class="font-medium text-[var(--accent)]">Zuordnen</span>
          </.link>

          <%!-- Review banner: bookings no rule matched land in the "Sonstiges"
                fallback. The click filters on them so the user can assign them
                manually. --%>
          <.link
            :if={@review_bucket}
            id="review-bucket-banner"
            patch={~p"/transactions?group_id=#{@review_bucket.group_id}"}
            class={hint_class()}
          >
            <span class="grid size-7 shrink-0 place-items-center rounded-lg bg-warning/15 text-warning">
              <.icon name="hero-question-mark-circle" class="size-4" />
            </span>
            <span class="flex-1">
              {@review_bucket.count} {ngettext("Buchung in", "Buchungen in", @review_bucket.count)} „Sonstiges" — bitte überprüfen
            </span>
            <span class="font-medium text-[var(--accent)]">Prüfen</span>
          </.link>

          <div
            id="transactions"
            phx-update="stream"
            phx-hook="DayHeaders"
            phx-viewport-bottom={!@end_of_list? && "load_more"}
          >
            <div
              id="transactions-empty"
              class="hidden py-16 text-center text-[13px] text-muted only:block"
            >
              Noch keine Transaktionen vorhanden.
            </div>

            <div
              :for={{dom_id, t} <- @streams.transactions}
              id={dom_id}
              data-day={Date.to_iso8601(t.booking_date)}
              data-id={t.id}
              phx-mounted={JS.ignore_attributes(["data-day-start"])}
              class="tx-row"
            >
              <div class="tx-day px-3 pb-1.5 pt-5 text-xs font-semibold text-muted">
                {day_label(t.booking_date)}
              </div>
              <div class={[
                "group flex items-center gap-3 rounded-xl px-3 py-2 transition-colors",
                t.splitted == 2 && "ml-8",
                cond do
                  @selected && @selected.id == t.id ->
                    "bg-[var(--accent-soft)]"

                  MapSet.member?(@selection, t.id) ->
                    "bg-[var(--bg-elevated)] ring-1 ring-[var(--accent-ring)]"

                  true ->
                    "hover:bg-[var(--bg-elevated)]"
                end
              ]}>
                <input
                  type="checkbox"
                  id={"select-#{t.id}"}
                  checked={MapSet.member?(@selection, t.id)}
                  phx-click="toggle_select"
                  phx-value-id={t.id}
                  aria-label="Buchung auswählen"
                  class={[
                    "size-4 shrink-0 cursor-pointer rounded accent-[var(--accent)] transition-opacity print:hidden",
                    if(MapSet.size(@selection) > 0,
                      do: "opacity-100",
                      else: "opacity-30 group-hover:opacity-100 focus:opacity-100"
                    )
                  ]}
                />
                <button
                  type="button"
                  id={"open-#{t.id}"}
                  phx-click="show_details"
                  phx-value-id={t.id}
                  aria-label={"Details zu #{counterparty(t)}"}
                  class="flex min-w-0 flex-1 cursor-pointer items-center gap-3 text-left"
                >
                  <MerchantIcon.avatar transaction={t} icons={@merchant_icons} />
                  <div class="min-w-0 flex-1">
                    <div class="flex items-center gap-2">
                      <span class="truncate text-[13.5px] font-medium text-strong">
                        {counterparty(t)}
                      </span>
                      <span
                        :if={Transactions.pending_status?(t.status)}
                        class="shrink-0 rounded-md bg-[var(--bg-soft)] px-1.5 py-0.5 text-[11px] text-muted"
                      >
                        vorgemerkt
                      </span>
                      <%!-- Split marker: the parent is only a bracket, the parts
                            are ordinary bookings with their own category. --%>
                      <span
                        :if={t.splitted == 1}
                        id={"split-parent-#{t.id}"}
                        class="inline-flex shrink-0 items-center gap-1 rounded-md bg-[var(--accent-soft)] px-1.5 py-0.5 text-[11px] text-[var(--accent)]"
                      >
                        <.icon name="hero-squares-2x2-mini" class="size-3" />
                        {length(t.parts)} {ngettext("Teil", "Teile", length(t.parts))}
                      </span>
                    </div>
                    <div class="truncate text-xs text-muted">
                      {t.purpose || t.transaction_type || "—"}
                    </div>
                  </div>
                  <span
                    :if={t.splitted != 1}
                    id={"category-#{t.id}"}
                    class={[
                      "hidden w-40 shrink-0 items-center gap-1.5 truncate text-xs sm:flex",
                      if(t.group_id, do: "text-muted", else: "font-medium text-[var(--accent)]")
                    ]}
                  >
                    <span
                      :if={t.group_id}
                      class="size-1.5 shrink-0 rounded-full"
                      style={"background: oklch(68% 0.15 #{MerchantIcon.hue(group_label(@groups, t.group_id))})"}
                    />
                    <span class="truncate">
                      {if(t.group_id, do: group_label(@groups, t.group_id), else: "Kategorie wählen")}
                    </span>
                  </span>
                  <span class="flex w-28 shrink-0 items-center justify-end gap-1.5">
                    <.icon
                      :if={t.checked}
                      name="hero-check-circle-mini"
                      class="size-3.5 text-[var(--positive)]"
                    />
                    <span class={[
                      "whitespace-nowrap text-[13.5px] font-medium tabular-nums",
                      amount_class(t.amount)
                    ]}>
                      {Format.amount(t.amount, t.currency, show_currency: @show_currency?)}
                    </span>
                  </span>
                </button>
              </div>
            </div>
          </div>

          <%!-- Right-click menu for rows: the RowContextMenu hook reports the
                row and pointer position, keeps the menu on screen and closes it. --%>
          <div id="tx-context-menu-root" phx-hook="RowContextMenu" data-target="transactions">
            <.context_menu
              :if={@context_menu}
              menu={@context_menu}
              filter={@filter}
              groups={@groups}
              rules={@rules}
            />
          </div>

          <div :if={!@end_of_list?} class="flex justify-center pt-2 print:hidden">
            <button id="load-more" type="button" phx-click="load_more" class={pill_class()}>
              Weitere Buchungen laden
            </button>
          </div>
        </div>

        <.details_panel
          transaction={@selected}
          groups={@groups}
          accounts={@accounts}
          merchant_icons={@merchant_icons}
          editing_note_id={@editing_note_id}
          editing_tags_id={@editing_tags_id}
          show_currency={@show_currency?}
          rules={@rules}
        />
      </div>

      <.split_modal
        :if={@splitting}
        transaction={@splitting}
        form={@split_form}
        groups={@groups}
        error={@split_error}
        show_currency={@show_currency?}
      />

      <TransactionModal.transaction_modal
        :if={@transaction_form}
        form={@transaction_form}
        accounts={@accounts}
        groups={@groups}
        new?={@editing_transaction == :new}
      />
    </Layouts.app>
    """
  end

  # Right-click menu for one booking, or for the whole selection when the
  # clicked row is part of it.
  attr :menu, :map, required: true
  attr :filter, :map, required: true
  attr :groups, :list, required: true
  attr :rules, :list, required: true

  defp context_menu(%{menu: %{bulk_count: count}} = assigns) when count > 1 do
    ~H"""
    <div id="tx-context-menu" role="menu" class={context_menu_class()} style={menu_style(@menu)}>
      <p class="truncate px-2.5 pb-1 pt-1.5 text-[11px] font-semibold text-muted">
        {@menu.bulk_count} Buchungen
      </p>
      <.menu_submenu id="ctx-bulk-groups" icon="hero-tag-mini" label="Kategorie setzen">
        <.menu_item
          :for={{label, id} <- @groups}
          id={"ctx-bulk-group-#{id}"}
          phx-click="context_menu"
          phx-value-event="bulk_apply"
          phx-value-bulk_group_id={id}
        >
          {label}
        </.menu_item>
      </.menu_submenu>
      <.menu_item
        id="ctx-bulk-check"
        icon="hero-check-circle-mini"
        phx-click="context_menu"
        phx-value-event="bulk_check"
        phx-value-checked="true"
      >
        Als geprüft markieren
      </.menu_item>
      <.menu_item
        id="ctx-bulk-uncheck"
        icon="hero-minus-circle-mini"
        phx-click="context_menu"
        phx-value-event="bulk_check"
        phx-value-checked="false"
      >
        Als ungeprüft markieren
      </.menu_item>
      <.menu_divider />
      <.menu_item
        id="ctx-clear-selection"
        icon="hero-x-mark-mini"
        phx-click="context_menu"
        phx-value-event="clear_selection"
      >
        Auswahl aufheben
      </.menu_item>
    </div>
    """
  end

  defp context_menu(assigns) do
    t = assigns.menu.transaction

    assigns =
      assign(assigns,
        t: t,
        name: counterparty_name(t),
        editable?: t.splitted != 1,
        rule_term: rule_term(t)
      )

    ~H"""
    <div id="tx-context-menu" role="menu" class={context_menu_class()} style={menu_style(@menu)}>
      <p class="truncate px-2.5 pb-1 pt-1.5 text-[11px] font-semibold text-muted">
        {counterparty(@t)}
      </p>
      <.menu_item
        :if={@name}
        id="ctx-search-counterparty"
        icon="hero-magnifying-glass-mini"
        phx-click="context_menu"
        phx-value-event="search_counterparty"
        phx-value-name={@name}
      >
        Suche nach „{@name}“
      </.menu_item>
      <.menu_item
        :if={@t.group_id}
        id="ctx-search-category"
        icon="hero-funnel-mini"
        patch={scoped_search_path(@filter, group_id: @t.group_id, all: "1")}
      >
        Alle in „{group_label(@groups, @t.group_id)}“
      </.menu_item>
      <.menu_item
        :if={@t.amount && !Decimal.eq?(@t.amount, 0)}
        id="ctx-search-amount"
        icon="hero-scale-mini"
        patch={similar_amount_path(@filter, @t.amount)}
      >
        Ähnlicher Betrag (±10 %)
      </.menu_item>

      <%= if @editable? do %>
        <.menu_divider />
        <.menu_submenu id="ctx-groups" icon="hero-tag-mini" label="Kategorie ändern">
          <.menu_item
            :for={{label, id} <- @groups}
            id={"ctx-group-#{id}"}
            icon={if(@t.group_id == id, do: "hero-check-mini")}
            phx-click="context_menu"
            phx-value-event="set_group"
            phx-value-transaction_id={@t.id}
            phx-value-group_id={id}
          >
            {label}
          </.menu_item>
        </.menu_submenu>
        <.menu_item
          id="ctx-toggle-checked"
          icon={if(@t.checked, do: "hero-minus-circle-mini", else: "hero-check-circle-mini")}
          phx-click="context_menu"
          phx-value-event="toggle_checked"
          phx-value-id={@t.id}
        >
          {if(@t.checked, do: "Als ungeprüft markieren", else: "Als geprüft markieren")}
        </.menu_item>
        <.menu_item
          id="ctx-edit"
          icon="hero-pencil-square-mini"
          phx-click="context_menu"
          phx-value-event="edit_transaction"
          phx-value-id={@t.id}
        >
          Bearbeiten
        </.menu_item>
        <.menu_item
          :if={!Transactions.pending_status?(@t.status)}
          id="ctx-split"
          icon="hero-squares-2x2-mini"
          phx-click="context_menu"
          phx-value-event="open_split"
          phx-value-id={@t.id}
        >
          Aufteilen
        </.menu_item>
      <% end %>

      <%= if @editable? and @rule_term != "" do %>
        <.menu_divider />
        <.menu_item id="ctx-new-rule" icon="hero-sparkles-mini" navigate={new_rule_path(@t)}>
          Neue Regel
        </.menu_item>
        <.menu_submenu
          :if={@rules != []}
          id="ctx-rules"
          icon="hero-plus-circle-mini"
          label="Regel erweitern"
        >
          <.menu_item
            :for={rule <- @rules}
            id={"ctx-extend-rule-#{rule.id}"}
            navigate={~p"/rules?#{%{extend: rule.id, term: @rule_term}}"}
          >
            {rule.name}
          </.menu_item>
        </.menu_submenu>
      <% end %>

      <.menu_divider />
      <.menu_item
        :for={{key, label, text} <- copy_values(@t)}
        id={"ctx-copy-#{key}"}
        icon="hero-clipboard-document-mini"
        phx-click={
          JS.dispatch("finance:copy", detail: %{text: text})
          |> JS.push("close_context_menu", value: %{copied: label})
        }
      >
        {label} kopieren
      </.menu_item>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, default: nil
  attr :patch, :string, default: nil
  attr :navigate, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  defp menu_item(%{patch: nil, navigate: nil} = assigns) do
    ~H"""
    <button type="button" id={@id} role="menuitem" class={menu_item_class()} {@rest}>
      <.menu_icon name={@icon} />
      <span class="truncate">{render_slot(@inner_block)}</span>
    </button>
    """
  end

  defp menu_item(assigns) do
    ~H"""
    <.link
      id={@id}
      role="menuitem"
      patch={@patch}
      navigate={@navigate}
      class={menu_item_class()}
      {@rest}
    >
      <.menu_icon name={@icon} />
      <span class="truncate">{render_slot(@inner_block)}</span>
    </.link>
    """
  end

  attr :name, :string, default: nil

  # An empty slot keeps the labels aligned when an entry has no icon.
  defp menu_icon(assigns) do
    ~H"""
    <span class="grid size-4 shrink-0 place-items-center text-muted">
      <.icon :if={@name} name={@name} class="size-4" />
    </span>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp menu_submenu(assigns) do
    ~H"""
    <details id={@id} class="group/sub">
      <summary class={[menu_item_class(), "list-none [&::-webkit-details-marker]:hidden"]}>
        <.menu_icon name={@icon} />
        <span class="flex-1 truncate">{@label}</span>
        <.icon
          name="hero-chevron-right-mini"
          class="size-4 shrink-0 text-muted transition-transform group-open/sub:rotate-90"
        />
      </summary>
      <div class="ml-4 max-h-56 overflow-y-auto border-l border-[var(--border-faint)] pl-1">
        {render_slot(@inner_block)}
      </div>
    </details>
    """
  end

  defp menu_divider(assigns) do
    ~H"""
    <div class="my-1 h-px bg-[var(--border-faint)]" role="separator"></div>
    """
  end

  defp context_menu_class do
    "fixed z-50 w-72 rounded-xl bg-[var(--bg-elevated)] p-1.5 shadow-xl ring-1 ring-[var(--border-faint)] print:hidden"
  end

  defp menu_item_class do
    [
      "flex w-full cursor-pointer items-center gap-2 rounded-lg px-2.5 py-1.5 text-left text-[13px] text-strong",
      "transition-colors hover:bg-[var(--bg-soft)] focus:bg-[var(--bg-soft)] focus:outline-none"
    ]
  end

  defp menu_style(menu), do: "left: #{menu.x}px; top: #{menu.y}px"

  # Values offered for copying, as {dom key, label, text}; empty ones are left out.
  defp copy_values(t) do
    [
      {"iban", "IBAN", t.iban},
      {"amount", "Betrag", t.amount && Format.amount(t.amount, t.currency, show_currency: false)},
      {"purpose", "Verwendungszweck", t.purpose}
    ]
    |> Enum.reject(fn {_key, _label, text} -> text in [nil, ""] end)
  end

  # Right-hand column (a full-screen sheet on phones) with everything that
  # can be done to one booking. Sits outside the stream, so it re-renders on
  # plain assign changes.
  attr :transaction, :any, required: true
  attr :groups, :list, required: true
  attr :accounts, :list, required: true
  attr :merchant_icons, :map, required: true
  attr :editing_note_id, :any, required: true
  attr :editing_tags_id, :any, required: true
  attr :show_currency, :boolean, required: true
  attr :rules, :list, required: true

  defp details_panel(%{transaction: nil} = assigns) do
    ~H"""
    <aside
      id="transaction-details"
      class="hidden rounded-[1.125rem] border border-dashed border-[var(--border-strong)] px-6 py-16 text-center lg:sticky lg:top-6 lg:block print:hidden"
    >
      <.icon name="hero-cursor-arrow-rays" class="size-6 text-muted" />
      <p class="mt-2 text-[13px] text-muted">Wähle eine Buchung, um Details zu sehen.</p>
    </aside>
    """
  end

  defp details_panel(assigns) do
    ~H"""
    <aside
      id="transaction-details"
      data-id={@transaction.id}
      phx-window-keydown="close_details"
      phx-key="Escape"
      class={[
        "fixed inset-0 z-50 overflow-y-auto bg-[var(--bg-elevated)] px-6 pb-8 pt-4 print:hidden",
        "lg:sticky lg:inset-auto lg:top-6 lg:z-auto lg:max-h-[calc(100vh-3rem)] lg:rounded-[1.125rem]",
        "lg:shadow-[var(--card-shadow)]"
      ]}
    >
      <div class="flex justify-end">
        <button
          type="button"
          id="close-details"
          phx-click="close_details"
          aria-label="Details schließen"
          class="grid size-8 place-items-center rounded-full text-muted transition hover:bg-[var(--bg-soft)] hover:text-strong"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <div class="text-center">
        <div class="flex justify-center [&>*]:size-14 [&>*]:rounded-2xl [&>*]:text-base">
          <MerchantIcon.avatar transaction={@transaction} icons={@merchant_icons} />
        </div>
        <h2 class="mt-3 text-[17px] font-semibold tracking-tight text-strong">
          {counterparty(@transaction)}
        </h2>
        <button
          :if={counterparty_name(@transaction)}
          type="button"
          id="search-counterparty"
          phx-click="search_counterparty"
          phx-value-name={counterparty_name(@transaction)}
          class="mt-1 inline-flex items-center gap-1 text-xs text-[var(--accent)] transition-opacity hover:opacity-80"
        >
          <.icon name="hero-magnifying-glass-mini" class="size-3.5" /> Alle Umsätze anzeigen
        </button>
        <p class={[
          "mt-2 text-4xl font-semibold tracking-tight tabular-nums",
          amount_class(@transaction.amount)
        ]}>
          {Format.amount(@transaction.amount, @transaction.currency, show_currency: @show_currency)}
        </p>
        <p class="mt-2 text-xs text-muted">
          {long_date(@transaction.booking_date)}
          <span :if={account_name(@accounts, @transaction.account_id)}>
            · {account_name(@accounts, @transaction.account_id)}
          </span>
          <span :if={@transaction.status}>· {@transaction.status}</span>
        </p>
      </div>

      <div class="mt-6 divide-y divide-[var(--border-faint)] rounded-xl bg-[var(--bg-base)] text-[13px]">
        <div
          :if={@transaction.splitted != 1}
          class="flex items-center justify-between gap-3 px-4 py-2.5"
        >
          <label for={"group-select-#{@transaction.id}"} class="text-muted">Kategorie</label>
          <form id={"set-group-form-#{@transaction.id}"} phx-change="set_group" class="min-w-0">
            <input type="hidden" name="transaction_id" value={@transaction.id} />
            <select
              name="group_id"
              id={"group-select-#{@transaction.id}"}
              class={[
                "max-w-[12rem] cursor-pointer truncate border-0 bg-transparent p-0 text-right text-[13px] focus:ring-0",
                if(@transaction.group_id,
                  do: "text-strong",
                  else: "font-medium text-[var(--accent)]"
                )
              ]}
            >
              <option value="">Kategorie wählen</option>
              <option
                :for={{label, id} <- @groups}
                value={id}
                selected={@transaction.group_id == id}
              >
                {label}
              </option>
            </select>
          </form>
        </div>

        <div :if={@transaction.splitted == 1} class="flex justify-between gap-3 px-4 py-2.5">
          <span class="text-muted">Aufgeteilt</span>
          <span class="text-strong">
            {length(@transaction.parts)} {ngettext("Teil", "Teile", length(@transaction.parts))}
          </span>
        </div>

        <div
          :if={@transaction.splitted != 1}
          class="flex items-center justify-between gap-3 px-4 py-2.5"
        >
          <span class="text-muted">Geprüft</span>
          <button
            id={"check-#{@transaction.id}"}
            type="button"
            role="switch"
            phx-click="toggle_checked"
            phx-value-id={@transaction.id}
            aria-pressed={to_string(@transaction.checked)}
            aria-label={
              if(@transaction.checked, do: "Prüfhaken entfernen", else: "Als geprüft markieren")
            }
            class={[
              "relative h-6 w-10 cursor-pointer rounded-full transition-colors",
              if(@transaction.checked,
                do: "bg-[var(--positive)]",
                else: "bg-[var(--border-strong)]"
              )
            ]}
          >
            <span class={[
              "absolute top-0.5 size-5 rounded-full bg-white shadow transition-[left]",
              if(@transaction.checked, do: "left-[1.125rem]", else: "left-0.5")
            ]} />
          </button>
        </div>

        <div class="px-4 py-2.5">
          <%= if @editing_tags_id == @transaction.id do %>
            <form id={"tag-form-#{@transaction.id}"} phx-submit="save_tags">
              <input type="hidden" name="transaction_id" value={@transaction.id} />
              <input
                type="text"
                name="tags"
                value={Enum.join(@transaction.tags, ", ")}
                autofocus
                placeholder="Tags, durch Komma getrennt"
                class={[field_class(), "w-full bg-[var(--bg-elevated)]!"]}
              />
              <.editor_buttons cancel="cancel_tag_editor" />
            </form>
          <% else %>
            <div class="flex items-start justify-between gap-3">
              <span class="text-muted">Tags</span>
              <div class="flex flex-wrap justify-end gap-1">
                <span
                  :for={tag <- @transaction.tags}
                  class="rounded-full bg-[var(--bg-elevated)] px-2 py-0.5 text-xs text-strong"
                >
                  #{tag}
                </span>
                <button
                  id={"edit-tags-#{@transaction.id}"}
                  type="button"
                  phx-click="open_tag_editor"
                  phx-value-id={@transaction.id}
                  class="text-[var(--accent)] hover:underline"
                >
                  {if(@transaction.tags == [], do: "Hinzufügen", else: "Bearbeiten")}
                </button>
              </div>
            </div>
          <% end %>
        </div>

        <div class="px-4 py-2.5">
          <%= cond do %>
            <% @editing_note_id == @transaction.id -> %>
              <form id={"note-form-#{@transaction.id}"} phx-submit="save_note">
                <input type="hidden" name="transaction_id" value={@transaction.id} />
                <textarea
                  name="notes"
                  rows="3"
                  autofocus
                  placeholder="Persönlicher Vermerk zu dieser Buchung…"
                  class={[field_class(), "block w-full bg-[var(--bg-elevated)]!"]}
                >{@transaction.notes}</textarea>
                <.editor_buttons cancel="cancel_note_editor" />
              </form>
            <% @transaction.notes in [nil, ""] -> %>
              <div class="flex justify-between gap-3">
                <span class="text-muted">Notiz</span>
                <button
                  id={"add-note-#{@transaction.id}"}
                  type="button"
                  phx-click="open_note_editor"
                  phx-value-id={@transaction.id}
                  class="text-[var(--accent)] hover:underline"
                >
                  Hinzufügen
                </button>
              </div>
            <% true -> %>
              <div class="flex justify-between gap-3">
                <span class="text-muted">Notiz</span>
                <button
                  id={"edit-note-#{@transaction.id}"}
                  type="button"
                  phx-click="open_note_editor"
                  phx-value-id={@transaction.id}
                  class="text-[var(--accent)] hover:underline"
                >
                  Bearbeiten
                </button>
              </div>
              <p class="mt-1 whitespace-pre-line text-strong">{@transaction.notes}</p>
          <% end %>
        </div>
      </div>

      <p
        :if={@transaction.purpose}
        class="mt-3 break-words rounded-xl bg-[var(--bg-base)] px-4 py-3 font-mono text-xs leading-relaxed text-default"
      >
        {@transaction.purpose}
      </p>

      <dl
        :if={detail_rows(@transaction) != []}
        class="mt-3 space-y-1.5 px-1 text-xs"
      >
        <div :for={{label, value} <- detail_rows(@transaction)} class="flex justify-between gap-3">
          <dt class="text-muted">{label}</dt>
          <dd class="truncate text-right text-strong">{value}</dd>
        </div>
      </dl>

      <div
        :if={@transaction.splitted != 1 and rule_term(@transaction) != ""}
        id="rule-from-transaction"
        class="mt-3 space-y-2 rounded-xl bg-[var(--bg-base)] px-4 py-3 text-[13px]"
      >
        <div class="flex items-center justify-between gap-3">
          <span class="text-muted">Regel</span>
          <.link
            id={"new-rule-#{@transaction.id}"}
            navigate={new_rule_path(@transaction)}
            class="text-[var(--accent)] hover:underline"
          >
            Neue Regel
          </.link>
        </div>
        <code class="block break-all text-xs text-default">{rule_term(@transaction)}</code>
        <form
          :if={@rules != []}
          id={"extend-rule-form-#{@transaction.id}"}
          phx-submit="extend_rule"
          class="flex items-center gap-2"
        >
          <input type="hidden" name="term" value={rule_term(@transaction)} />
          <select
            name="rule_id"
            aria-label="Bestehende Regel"
            class={[field_class(), "min-w-0 flex-1 bg-[var(--bg-elevated)]!"]}
          >
            <option value="">Bestehende Regel wählen…</option>
            <option :for={rule <- @rules} value={rule.id}>{rule.name}</option>
          </select>
          <button type="submit" class={pill_class()}>Erweitern</button>
        </form>
      </div>

      <div
        :if={@transaction.splitted != 1 and present?(@transaction.purpose)}
        id="merchant-from-transaction"
        class="mt-3 flex items-center justify-between gap-3 rounded-xl bg-[var(--bg-base)] px-4 py-3 text-[13px]"
      >
        <span class="text-muted">
          Händler{if @transaction.merchant, do: ": #{@transaction.merchant}"}
        </span>
        <.link
          id={"assign-merchant-#{@transaction.id}"}
          navigate={~p"/merchants?#{%{assign: merchant_term(@transaction)}}"}
          class="text-[var(--accent)] hover:underline"
        >
          Händler zuordnen
        </.link>
      </div>

      <div class="mt-6 flex flex-wrap justify-center gap-2">
        <button
          :if={@transaction.splitted != 1}
          id={"edit-transaction-#{@transaction.id}"}
          type="button"
          phx-click="edit_transaction"
          phx-value-id={@transaction.id}
          class={pill_class()}
        >
          <.icon name="hero-pencil-square-mini" class="size-4" /> Bearbeiten
        </button>
        <button
          :if={@transaction.splitted != 1}
          id={"split-#{@transaction.id}"}
          type="button"
          phx-click="open_split"
          phx-value-id={@transaction.id}
          class={pill_class()}
        >
          <.icon name="hero-squares-2x2-mini" class="size-4" /> Splitten
        </button>
        <button
          :if={@transaction.splitted == 1}
          id={"undo-split-#{@transaction.id}"}
          type="button"
          phx-click="undo_split"
          phx-value-id={@transaction.id}
          data-confirm="Splitbuchungen durch ursprüngliche Buchung ersetzen? Ersetzte Umsätze können NICHT wiederhergestellt werden!"
          class={[pill_class(), "hover:text-[var(--negative)]!"]}
        >
          <.icon name="hero-arrow-uturn-left-mini" class="size-4" /> Split aufheben
        </button>
      </div>
    </aside>
    """
  end

  attr :cancel, :string, required: true

  defp editor_buttons(assigns) do
    ~H"""
    <div class="mt-2 flex items-center justify-end gap-2 text-xs">
      <button type="button" phx-click={@cancel} class="px-2 py-1 text-muted hover:text-strong">
        Abbrechen
      </button>
      <button
        type="submit"
        class="rounded-full bg-[var(--accent)] px-3 py-1 font-medium text-[var(--accent-fg)] hover:bg-[var(--accent-hover)]"
      >
        Speichern
      </button>
    </div>
    """
  end

  defp pill_class do
    "inline-flex cursor-pointer items-center gap-1.5 rounded-full bg-[var(--bg-soft)] px-3.5 py-1.5 " <>
      "text-[13px] font-medium text-strong transition hover:bg-[var(--border-strong)] active:scale-[0.98]"
  end

  defp field_class do
    "rounded-[10px] border-0 bg-[var(--bg-soft)] px-3 py-1.5 text-[13px] text-strong " <>
      "placeholder:text-[var(--text-muted)] focus:outline-none focus:ring-2 focus:ring-[var(--accent-ring)]"
  end

  defp hint_class do
    "flex items-center gap-3 rounded-2xl bg-[var(--bg-elevated)] px-4 py-2.5 text-[13px] text-strong " <>
      "shadow-[var(--card-shadow)] transition hover:-translate-y-px"
  end

  # Filters behind the "Filter" button; the panel starts open when one is set.
  defp more_filters_active?(filter) do
    filter.account_group_id != nil or filter.tag not in [nil, ""] or
      filter.date_scope == :explicit or filter.min_amount != nil or filter.max_amount != nil or
      filter.status != nil or filter.unchecked
  end

  defp period_label(%{date_scope: :search}), do: "Alle Zeiträume"
  defp period_label(%{from_date: nil, to_date: nil}), do: "Alle Zeiträume"

  defp period_label(%{date_scope: :month, from_date: %Date{} = from}),
    do: "#{month_name(from)} #{from.year}"

  defp period_label(%{from_date: from, to_date: to}),
    do: "#{short_date(from)} – #{short_date(to)}"

  defp short_date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")
  defp short_date(_), do: "…"

  @weekdays ~w(Montag Dienstag Mittwoch Donnerstag Freitag Samstag Sonntag)
  @months ~w(Januar Februar März April Mai Juni Juli August September Oktober November Dezember)

  defp month_name(%Date{month: month}), do: Enum.at(@months, month - 1)

  defp long_date(%Date{} = date) do
    weekday = Enum.at(@weekdays, Date.day_of_week(date) - 1)
    year = if date.year == Date.utc_today().year, do: "", else: " #{date.year}"
    "#{weekday}, #{date.day}. #{month_name(date)}#{year}"
  end

  defp long_date(_), do: "—"

  defp day_label(%Date{} = date) do
    case Date.diff(Date.utc_today(), date) do
      0 -> "Heute"
      1 -> "Gestern"
      _ -> long_date(date)
    end
  end

  defp account_name(_accounts, nil), do: nil

  defp account_name(accounts, id) do
    case Enum.find(accounts, &(&1.id == id)) do
      nil -> nil
      account -> account.name
    end
  end

  # Payment details worth showing when present, in reading order.
  defp detail_rows(transaction) do
    [
      {"Art", transaction.transaction_type},
      {"IBAN", transaction.iban},
      {"Wertstellung",
       transaction.value_date != transaction.booking_date && transaction.value_date &&
         short_date(transaction.value_date)},
      {"Mandatsreferenz", transaction.mandate_reference},
      {"Gläubiger-ID", transaction.creditor_id},
      {"Kundenreferenz", transaction.customer_reference}
    ]
    |> Enum.reject(fn {_label, value} -> value in [nil, false, ""] end)
  end

  attr :transaction, :map, required: true
  attr :form, :map, required: true
  attr :groups, :list, required: true, doc: "`{label, id}` category options"
  attr :error, :string, default: nil
  attr :show_currency, :boolean, default: true

  defp split_modal(assigns) do
    ~H"""
    <div
      id="split-modal"
      class="fixed inset-0 z-50 grid place-items-center bg-black/40 p-4"
      phx-window-keydown="close_split"
      phx-key="escape"
    >
      <div class="w-full max-w-xl rounded-lg border border-base-300 bg-base-100 shadow-xl">
        <div class="flex items-baseline justify-between border-b border-base-300 px-5 py-3">
          <h2 class="text-sm font-medium">Splitbuchung: {counterparty(@transaction)}</h2>
          <span class={[
            "font-mono tabular-nums text-sm",
            amount_class(@transaction.amount)
          ]}>
            Rest {Format.amount(@transaction.amount, @transaction.currency,
              show_currency: @show_currency
            )}
          </span>
        </div>

        <form
          id="split-form"
          phx-change="update_split"
          phx-submit="save_split"
          class="space-y-3 px-5 py-4"
        >
          <div>
            <label class="text-xs text-base-content/70">Name</label>
            <input
              type="text"
              name="split[payee]"
              value={@form["payee"]}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>

          <div>
            <label class="text-xs text-base-content/70">Verwendungszweck</label>
            <input
              type="text"
              name="split[purpose]"
              value={@form["purpose"]}
              class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
            />
          </div>

          <div class="grid gap-3 sm:grid-cols-2">
            <div>
              <label class="text-xs text-base-content/70">Betrag</label>
              <input
                type="number"
                step="0.01"
                name="split[amount]"
                value={@form["amount"]}
                placeholder="0,00"
                aria-label="Betrag"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm text-right font-mono tabular-nums"
              />
            </div>

            <div>
              <label class="text-xs text-base-content/70">Kategorie</label>
              <select
                name="split[group_id]"
                aria-label="Kategorie"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-sm"
              >
                <option value="">— Kategorie wählen —</option>
                <option
                  :for={{label, id} <- @groups}
                  value={id}
                  selected={to_string(id) == @form["group_id"]}
                >
                  {label}
                </option>
              </select>
            </div>
          </div>

          <p class="text-xs text-base-content/50">
            Geben Sie den Betrag ein, den Sie splitten möchten. Der Rest bleibt als eigene Buchung bestehen.
          </p>

          <div class="flex flex-wrap items-center gap-2 text-xs">
            <span class="text-base-content/60">USt abtrennen:</span>
            <button
              type="button"
              phx-click="split_vat"
              phx-value-rate="19"
              class="rounded-md border border-base-300 px-2 py-1 hover:bg-base-200"
            >
              19 % USt
            </button>
            <button
              type="button"
              phx-click="split_vat"
              phx-value-rate="7"
              class="rounded-md border border-base-300 px-2 py-1 hover:bg-base-200"
            >
              7 % USt
            </button>
          </div>

          <div :if={@error} class="text-sm text-error">{@error}</div>

          <div class="flex items-center justify-end gap-2 pt-2">
            <button
              type="button"
              phx-click="close_split"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
            <button
              type="button"
              phx-click="next_split"
              id="split-next"
              class="rounded-md border border-primary/40 px-3 py-1.5 text-sm font-medium text-primary hover:bg-primary/10"
            >
              Nächster Split
            </button>
            <button
              type="submit"
              id="split-done"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Fertig
            </button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  defp counterparty(%{payee: payee}) when is_binary(payee) and payee != "", do: payee
  defp counterparty(%{payer: payer}) when is_binary(payer) and payer != "", do: payer
  defp counterparty(_), do: "—"

  # Name to search for, nil when the booking has none.
  defp counterparty_name(transaction) do
    case counterparty(transaction) do
      "—" -> nil
      name -> name
    end
  end

  # Rule expression that matches this booking: the counterparty's name as a
  # phrase, or its IBAN when there is no name. Quotes would end the phrase.
  defp rule_term(transaction) do
    case {counterparty(transaction), transaction.iban} do
      {"—", iban} when is_binary(iban) and iban != "" -> "remote_account:#{iban}"
      {"—", _iban} -> ""
      {name, _iban} -> ~s(name:"#{String.replace(name, "\"", "")}")
    end
  end

  # Prefills the merchant assignment with the purpose text; the user trims it
  # to the stable part (e.g. the terminal id).
  defp merchant_term(transaction),
    do: ~s(purpose:"#{String.replace(transaction.purpose, "\"", "")}")

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp new_rule_path(transaction) do
    ~p"/rules?#{%{new: rule_term(transaction), name: counterparty(transaction), group_id: transaction.group_id || ""}}"
  end

  defp amount_class(nil), do: ""

  defp amount_class(%Decimal{} = d) do
    # Only money coming in is coloured; spending stays neutral.
    if Decimal.negative?(d), do: "text-strong", else: "text-[var(--positive)]"
  end
end
