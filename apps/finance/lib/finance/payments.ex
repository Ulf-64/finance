defmodule Finance.Payments do
  @moduledoc """
  Payment initiation and the payment outbox.

  Drafts are written locally first and stay in the outbox until the user sends
  them. Sending hands one or more drafts to the configured
  `Finance.Banking.PaymentSource` as a single payment — a batch shares one bank
  approval. PSD2 authorisation is interactive: the money only moves after the
  customer approved the payment in their banking app. The status the bank
  reports is polled until `final_status` is reached.

  PSD2 payment initiation covers credit transfers only. Direct debits and
  foreign currency are not part of it — see `docs/banking.md`; direct debits
  live in `Finance.DirectDebits` and are handed to the bank as pain.008 files.
  Standing orders are managed locally by `Finance.StandingOrders`.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Banking.BankConnection
  alias Finance.Banking.PaymentSource
  alias Finance.Payments.FintsReconcileWorker
  alias Finance.Payments.FintsSyncWorker
  alias Finance.Payments.PaymentOrder
  alias Finance.Recipients
  alias Finance.Repo
  alias Finance.Transaction

  @doc """
  Returns the accounts a payment can be sent from: they must belong to an
  active bank connection and have an IBAN.
  """
  def list_payable_accounts(%Scope{} = scope) do
    from(a in Account,
      join: c in BankConnection,
      on: c.id == a.bank_connection_id,
      where:
        a.user_id == ^scope.user.id and c.status == "active" and
          not is_nil(a.iban),
      order_by: a.name
    )
    |> Repo.all()
  end

  @doc """
  Returns the own accounts that can receive an internal transfer.

  Any own account with a matching IBAN qualifies — a bank connection is not
  required, because a transfer to an account at another bank runs as a regular
  SEPA credit transfer (§8.4.1).
  """
  def list_internal_accounts(%Scope{} = scope) do
    from(a in Account,
      where: a.user_id == ^scope.user.id and not is_nil(a.iban) and a.closed == false,
      order_by: a.name
    )
    |> Repo.all()
  end

  @doc "Drafts waiting in the outbox, oldest first."
  def list_drafts(%Scope{} = scope) do
    from(o in PaymentOrder,
      where: o.user_id == ^scope.user.id and o.status == "draft",
      order_by: [asc: o.inserted_at],
      preload: [:account, :target_account]
    )
    |> Repo.all()
  end

  @doc """
  Orders already handed to the bank, newest first. `:limit` and `:offset`
  page through them; without `:limit` all are returned.
  """
  def list_sent_orders(%Scope{} = scope, opts \\ []) do
    from(o in PaymentOrder,
      where: o.user_id == ^scope.user.id and o.status != "draft",
      order_by: [desc: o.sent_at, desc: o.inserted_at, desc: o.id],
      preload: [:account, :target_account]
    )
    |> page(opts)
    |> Repo.all()
  end

  # SQLite accepts OFFSET only together with LIMIT.
  defp page(query, opts) do
    case Keyword.fetch(opts, :limit) do
      {:ok, limit} -> query |> limit(^limit) |> offset(^Keyword.get(opts, :offset, 0))
      :error -> query
    end
  end

  def get_order!(%Scope{} = scope, id) do
    PaymentOrder
    |> where(user_id: ^scope.user.id, id: ^id)
    |> preload([:account, :target_account])
    |> Repo.one!()
  end

  def change_order(%PaymentOrder{} = order, attrs \\ %{}) do
    PaymentOrder.changeset(order, attrs)
  end

  ## Drafts

  @doc """
  Stores a transfer in the outbox without contacting the bank.

  A draft with `payment_type: "INTERNAL"` or `"INST_INTERNAL"` transfers money
  between two own accounts. The target account must be passed as
  `target_account_id`; its owner name and IBAN are copied into the creditor
  fields the bank needs.
  """
  def create_draft(%Scope{} = scope, attrs) do
    with {:ok, account} <- owned_account(scope, attrs),
         {:ok, attrs} <- resolve_internal_transfer(scope, account, attrs) do
      order = %PaymentOrder{
        user_id: scope.user.id,
        account_id: account.id,
        debtor_iban: account.iban,
        # `provider` is NOT NULL in the table; the real provider is set on send.
        provider: "outbox",
        state: random_state(),
        status: "draft",
        final_status: false
      }

      order
      |> PaymentOrder.changeset(attrs)
      |> require_fints_remittance(account)
      |> Repo.insert()
      |> preload_account()
    end
  end

  @doc "Updates a draft that has not been sent yet."
  def update_draft(%Scope{} = scope, %PaymentOrder{} = order, attrs) do
    with {:ok, order} <- fetch_draft(scope, order),
         {:ok, account} <- owned_account(scope, attrs),
         {:ok, attrs} <- resolve_internal_transfer(scope, account, attrs) do
      order
      |> Ecto.Changeset.change(%{debtor_iban: account.iban, account_id: account.id})
      |> PaymentOrder.changeset(attrs)
      |> require_fints_remittance(account)
      |> Repo.update()
      |> preload_account()
    end
  end

  @doc "Removes a draft from the outbox."
  def delete_draft(%Scope{} = scope, %PaymentOrder{} = order) do
    with {:ok, order} <- fetch_draft(scope, order) do
      Repo.delete(order)
    end
  end

  @doc """
  Creates the order and starts the payment at the provider.

  Returns `{:ok, order}` with `authorization_url` set — the caller redirects
  the customer there. A provider failure leaves the order behind with
  `status: "failed"` so the attempt stays visible.
  """
  def create_transfer(%Scope{} = scope, attrs) do
    with {:ok, _account, _connection} <- payable_account(scope, attrs),
         {:ok, order} <- create_draft(scope, attrs),
         {:ok, [sent]} <- send_orders(scope, [order.id]) do
      {:ok, sent}
    end
  end

  @doc """
  Sends the selected drafts as one payment to the bank.

  All selected drafts must belong to the same account and payment type, since
  one PSD2 payment has a single debtor and a single payment type. With more
  than one draft they share a `batch_id` and the same provider payment, so the
  customer approves the whole batch once.

  Returns `{:ok, orders}` with the provider's `authorization_url` on every
  order; the caller redirects to the lead order's URL.
  """
  def send_orders(%Scope{} = scope, ids) do
    with {:ok, orders} <- drafts_by_ids(scope, ids),
         :ok <- ensure_same_account(orders),
         :ok <- ensure_same_payment_type(orders),
         {:ok, _account, connection} <-
           payable_account(scope, %{account_id: hd(orders).account_id}),
         :ok <- ensure_psd2_connection(connection) do
      lead = hd(orders)
      batch_id = if length(orders) > 1, do: Ecto.UUID.generate(), else: nil
      sent_at = DateTime.utc_now() |> DateTime.truncate(:second)
      request = payment_request(lead, orders)

      case PaymentSource.impl().start_payment(request) do
        {:ok, started} ->
          orders = Enum.map(orders, &mark_sent(&1, started, connection, batch_id, sent_at))
          remember_recipients(scope, orders)
          {:ok, orders}

        {:error, reason} ->
          Enum.each(orders, &mark_failed(&1, reason, connection, batch_id, sent_at))
          {:error, reason}
      end
    end
  end

  @doc """
  Sends a single draft through the native FinTS client.

  Only single transfers are supported: every payment needs its own TAN
  approval, so a batch would trigger one TAN per order. The order's account
  must belong to a connection with `provider = "fints"` and
  `metadata["profile"]`.

  `opts` go to `Finance.Banking.transfer_fints/4`; pass `:on_challenge` to
  answer PIN/TAN requests and `:on_vop` to decide a name deviation.
  """
  def send_orders_fints(%Scope{} = scope, ids, opts \\ []) do
    with {:ok, orders} <- drafts_by_ids(scope, ids),
         :ok <- ensure_single_order(orders),
         :ok <- ensure_same_account(orders),
         {:ok, account, connection} <-
           payable_account(scope, %{account_id: hd(orders).account_id}),
         :ok <- ensure_fints_connection(connection),
         {:ok, profile} <- fints_profile(connection) do
      do_send_fints(scope, hd(orders), account, connection, profile, opts)
    end
  end

  @doc """
  True when `order` is a scheduled FinTS transfer that the bank still holds:
  sent, not final, and due after today (Europe/Berlin).
  """
  def scheduled_deletable?(%PaymentOrder{} = order) do
    order.provider == "fints" and not order.final_status and
      order.status in ~w(accepted sent pending) and
      match?(%Date{}, order.requested_execution_date) and
      Date.after?(order.requested_execution_date, berlin_today())
  end

  @doc """
  Deletes a scheduled FinTS transfer at the bank and marks the order as
  revoked.

  The bank's list of scheduled transfers is searched for the order: by the
  order id the bank returned on sending, or, for orders sent before that id
  was stored, by creditor IBAN, amount, execution date and end-to-end id.
  `opts[:on_challenge]` answers PIN/TAN requests.
  """
  def delete_scheduled_fints(%Scope{} = scope, id, opts \\ []) do
    order = get_order!(scope, id)

    with :ok <- ensure_scheduled_deletable(order),
         %BankConnection{} = connection <-
           order_connection(order) || {:error, :no_bank_connection},
         {:ok, profile} <- fints_profile(connection),
         {:ok, _code} <-
           Finance.Banking.delete_scheduled_fints(
             scope,
             profile,
             order.account.iban,
             &select_scheduled(order, &1),
             opts
           ) do
      {:ok, mark_revoked(order)}
    end
  end

  @doc "Changeset for the change form of a scheduled FinTS transfer."
  def change_scheduled_order(%PaymentOrder{} = order, attrs \\ %{}) do
    PaymentOrder.scheduled_change_changeset(order, attrs, berlin_today())
  end

  @doc """
  Changes amount, execution date and remittance information of a scheduled
  FinTS transfer at the bank and stores them on the order.

  The order is found in the bank's list as for `delete_scheduled_fints/3`.
  Returns `{:error, changeset}` for invalid input; `opts[:on_challenge]` and
  `opts[:on_vop]` answer TAN and Verification of Payee prompts.
  """
  def change_scheduled_fints(%Scope{} = scope, id, attrs, opts \\ []) do
    order = get_order!(scope, id)
    changeset = change_scheduled_order(order, attrs)

    with true <- scheduled_deletable?(order) || {:error, :not_changeable},
         {:ok, changed} <- Ecto.Changeset.apply_action(changeset, :update),
         %BankConnection{} = connection <-
           order_connection(order) || {:error, :no_bank_connection},
         {:ok, profile} <- fints_profile(connection),
         {:ok, result} <-
           Finance.Banking.change_scheduled_fints(
             scope,
             profile,
             order.account.iban,
             &select_scheduled(order, &1),
             %{
               amount: changed.amount,
               requested_execution_date: changed.requested_execution_date,
               remittance: changed.remittance
             },
             opts
           ) do
      {:ok, mark_changed(order, changed, result)}
    end
  end

  defp mark_changed(order, changed, result) do
    order
    |> Ecto.Changeset.change(
      amount: changed.amount,
      requested_execution_date: changed.requested_execution_date,
      remittance: changed.remittance,
      provider_payment_id: result["bank_reference"] || order.provider_payment_id,
      status_reason: "Bei der Bank geändert"
    )
    |> Repo.update!()
    |> Repo.preload([:account, :target_account], force: true)
  end

  defp ensure_scheduled_deletable(order) do
    if scheduled_deletable?(order), do: :ok, else: {:error, :not_deletable}
  end

  @doc false
  # Picks the bank's entry for `order` from the listed scheduled transfers.
  def select_scheduled(%PaymentOrder{} = order, listed) do
    # The id from sending is preferred, but banks may list the order under
    # another id or none, so the payment data is the fallback.
    by_id =
      Enum.filter(
        listed,
        &(is_binary(order.provider_payment_id) and &1.order_id == order.provider_payment_id)
      )

    matches = if by_id == [], do: Enum.filter(listed, &same_payment?(order, &1)), else: by_id

    case matches do
      [entry] ->
        {:ok, entry}

      [] ->
        log_scheduled_miss(order, listed)
        {:error, :scheduled_not_found}

      _many ->
        {:error, :scheduled_ambiguous}
    end
  end

  defp same_payment?(order, entry) do
    same_iban?(order, entry) and same_amount?(order, entry) and near_date?(order, entry) and
      (is_nil(order.end_to_end_id) or entry.end_to_end_id == order.end_to_end_id)
  end

  defp same_iban?(order, entry),
    do: normalize_iban(entry.creditor_iban) == normalize_iban(order.creditor_iban)

  # Banks move a date on a weekend or holiday to a business day and list
  # the order with that date.
  defp near_date?(order, entry) do
    case date_diff(order, entry) do
      nil -> false
      days -> abs(days) <= 7
    end
  end

  defp date_diff(%{requested_execution_date: %Date{} = requested}, %{
         execution_date: %Date{} = listed
       }),
       do: Date.diff(listed, requested)

  defp date_diff(_order, _entry), do: nil

  defp same_amount?(order, entry),
    do: is_struct(entry.amount, Decimal) and Decimal.equal?(entry.amount, order.amount)

  # Logs only which fields matched, never payment data.
  defp log_scheduled_miss(order, listed) do
    entries =
      Enum.map(listed, fn entry ->
        %{
          order_id?: is_binary(entry.order_id),
          id:
            is_binary(order.provider_payment_id) and entry.order_id == order.provider_payment_id,
          iban: same_iban?(order, entry),
          amount: same_amount?(order, entry),
          date_diff: date_diff(order, entry),
          end_to_end_id: is_nil(order.end_to_end_id) or entry.end_to_end_id == order.end_to_end_id
        }
      end)

    Logger.warning(
      "FinTS: scheduled order #{order.id} not in the bank's list of #{length(listed)}: " <>
        inspect(entries)
    )
  end

  defp normalize_iban(nil), do: nil
  defp normalize_iban(iban), do: iban |> String.replace(~r/\s/, "") |> String.upcase()

  defp mark_revoked(order) do
    order
    |> PaymentOrder.provider_changeset(%{
      status: "revoked",
      status_reason: "Bei der Bank gelöscht",
      final_status: true
    })
    |> Repo.update!()
    |> Repo.preload([:account, :target_account])
  end

  @doc """
  Reconciles a sent FinTS order with a booked transaction.

  Runs a fresh sync for the connection's profile and looks for an outgoing
  transaction on the debtor account with the same creditor IBAN and amount
  within `:window_days` (default 14) after `sent_at`.
  """
  def reconcile_fints(%Scope{} = scope, %PaymentOrder{} = order, opts \\ []) do
    order = get_order!(scope, order.id)

    with %BankConnection{} = connection <- order_connection(order),
         {:ok, profile} <- fints_profile(connection),
         {:ok, _summary} <- Finance.Banking.sync_fints(scope, profile, opts) do
      reconcile_from_ledger(order, opts)
    else
      nil -> {:error, :no_bank_connection}
      {:error, _} = error -> error
    end
  end

  @doc """
  Matches open FinTS orders against transactions already in the ledger.

  Does not contact the bank. Run this after a bank sync imported the statement.
  """
  def reconcile_pending_fints(user_id) when is_integer(user_id) do
    from(o in PaymentOrder,
      where:
        o.user_id == ^user_id and o.provider == "fints" and
          o.final_status == false and o.status != "draft",
      order_by: [asc: o.id]
    )
    |> Repo.all()
    |> Enum.map(&reconcile_from_ledger/1)
  end

  @doc "Enqueues ledger reconciliation for a user's open FinTS orders."
  def reconcile_fints_async(user_id) when is_integer(user_id) do
    %{"user_id" => user_id}
    |> FintsReconcileWorker.new()
    |> Oban.insert()
  end

  @doc "Matches one order against existing transactions."
  def reconcile_from_ledger(%PaymentOrder{} = order, opts \\ []) do
    case find_matching_transaction(order, opts) do
      nil -> {:error, :not_found}
      transaction -> {:ok, mark_reconciled(order, transaction)}
    end
  end

  @doc """
  Returns the payment provider for an account: `:psd2`, `:fints` or
  `:unsupported`.
  """
  def account_provider(%Scope{} = scope, account_id) do
    with {:ok, account} <- owned_account(scope, %{account_id: account_id}),
         %BankConnection{} = connection <- connection_for(account) do
      cond do
        connection.status != "active" -> :unsupported
        connection.provider == "fints" -> :fints
        connection.provider == PaymentSource.impl().provider() -> psd2_provider()
        true -> :unsupported
      end
    else
      _ -> :unsupported
    end
  end

  @doc """
  Handles the bank redirect. Finds the order by `state`, refreshes its status
  and returns it.
  """
  def complete_authorization(%Scope{} = scope, state) do
    with {:ok, state} <- presence(state),
         %PaymentOrder{} = order <-
           Repo.get_by(PaymentOrder, user_id: scope.user.id, state: state) do
      refresh(order)
    else
      nil -> {:error, :unknown_state}
      {:error, _} = error -> error
    end
  end

  @doc """
  Re-reads the payment status from the provider.

  Orders sent as a batch share one provider payment, so the reported status is
  written to every order of that payment.
  """
  def refresh(%PaymentOrder{provider_payment_id: nil} = order), do: {:ok, order}

  def refresh(%PaymentOrder{} = order) do
    if order.provider == PaymentSource.impl().provider() do
      case PaymentSource.impl().fetch_payment(order.provider_payment_id) do
        {:ok, state} ->
          updated = update_provider_status(order.provider_payment_id, state)
          {:ok, Enum.find(updated, order, &(&1.id == order.id))}

        {:error, _} = error ->
          error
      end
    else
      # FinTS orders are reconciled from the account statement, not polled via
      # the PSD2 payment API.
      {:ok, order}
    end
  end

  @doc """
  Cancels a payment that has not been executed yet. The provider decides
  whether cancellation is still possible; the returned status reflects that.
  """
  def cancel(%Scope{} = scope, %PaymentOrder{} = order) do
    order = get_order!(scope, order.id)

    cond do
      is_nil(order.provider_payment_id) ->
        {:error, :not_started}

      PaymentOrder.final?(order) ->
        {:error, :already_final}

      true ->
        _ = PaymentSource.impl().delete_payment(order.provider_payment_id)
        refresh(order)
    end
  end

  @doc "Orders whose status can still change, one per provider payment."
  def open_orders do
    provider = PaymentSource.impl().provider()

    from(o in PaymentOrder,
      where:
        o.final_status == false and not is_nil(o.provider_payment_id) and
          o.provider == ^provider,
      group_by: o.provider_payment_id,
      select: min(o.id)
    )
    |> Repo.all()
  end

  ## Provider

  defp payment_request(lead, orders) do
    %{
      aspsp: %{name: lead.aspsp_name, country: lead.aspsp_country},
      payment_type: provider_payment_type(lead),
      redirect_url: redirect_url(),
      state: lead.state,
      debtor: %{iban: lead.debtor_iban, name: nil},
      transactions:
        Enum.map(orders, fn order ->
          %{
            name: order.creditor_name,
            iban: order.creditor_iban,
            bic: order.creditor_bic,
            amount: order.amount,
            currency: order.currency,
            remittance: order.remittance,
            end_to_end_id: order.end_to_end_id,
            requested_execution_date: order.requested_execution_date
          }
        end)
    }
  end

  # An internal transfer is its own payment type in the app but leaves the bank
  # as a regular SEPA credit transfer when source and target are not at the
  # same institute (§8.4.1). The instant variant stays an instant payment.
  defp provider_payment_type(%PaymentOrder{payment_type: "INTERNAL"}), do: "SEPA"
  defp provider_payment_type(%PaymentOrder{payment_type: "INST_INTERNAL"}), do: "INST_SEPA"
  defp provider_payment_type(%PaymentOrder{payment_type: payment_type}), do: payment_type

  defp mark_sent(order, started, connection, batch_id, sent_at) do
    order
    |> PaymentOrder.provider_changeset(%{
      provider: connection.provider,
      aspsp_name: connection.aspsp_name,
      aspsp_country: connection.aspsp_country,
      provider_payment_id: started.payment_id,
      status: started.status || "RCVD",
      authorization_url: started.url,
      batch_id: batch_id,
      sent_at: sent_at
    })
    |> Repo.update!()
    |> Repo.preload([:account, :target_account])
  end

  defp mark_failed(order, reason, connection, batch_id, sent_at) do
    order
    |> PaymentOrder.provider_changeset(%{
      provider: connection.provider,
      aspsp_name: connection.aspsp_name,
      aspsp_country: connection.aspsp_country,
      status: "failed",
      status_reason: inspect(reason),
      final_status: true,
      batch_id: batch_id,
      sent_at: sent_at
    })
    |> Repo.update!()
  end

  defp update_provider_status(provider_payment_id, state) do
    from(o in PaymentOrder, where: o.provider_payment_id == ^provider_payment_id)
    |> Repo.all()
    |> Enum.map(fn order ->
      order
      |> PaymentOrder.provider_changeset(%{
        status: state.status,
        status_reason: state.status_reason,
        final_status: state.final_status || PaymentOrder.final_status?(state.status),
        raw: state.raw
      })
      |> Repo.update!()
    end)
  end

  # Own accounts stay out of the recipient list; they are chosen from the
  # account list rather than typed as a payee.
  defp remember_recipients(scope, orders) do
    orders
    |> Enum.reject(&PaymentOrder.internal?/1)
    |> Enum.each(fn order ->
      Recipients.remember(scope, %{
        "name" => order.creditor_name,
        "iban" => order.creditor_iban,
        "bic" => order.creditor_bic
      })
    end)
  end

  defp drafts_by_ids(_scope, []), do: {:error, :nothing_selected}

  defp drafts_by_ids(%Scope{} = scope, ids) do
    ids = Enum.map(ids, &normalize_id/1) |> Enum.uniq()

    orders =
      from(o in PaymentOrder,
        where: o.user_id == ^scope.user.id and o.id in ^ids,
        order_by: [asc: o.id],
        preload: [:account]
      )
      |> Repo.all()

    cond do
      Enum.all?(orders, &PaymentOrder.draft?/1) and length(orders) == length(ids) ->
        {:ok, orders}

      true ->
        {:error, :not_a_draft}
    end
  end

  defp ensure_same_account([order | rest]) do
    if Enum.all?(rest, &(&1.account_id == order.account_id)) do
      :ok
    else
      {:error, :mixed_accounts}
    end
  end

  defp ensure_same_payment_type([order | rest]) do
    if Enum.all?(rest, &(&1.payment_type == order.payment_type)) do
      :ok
    else
      {:error, :mixed_payment_types}
    end
  end

  defp psd2_provider do
    if Finance.Banking.psd2_enabled?(), do: :psd2, else: :unsupported
  end

  defp ensure_single_order([_order]), do: :ok
  defp ensure_single_order(_orders), do: {:error, :batch_not_supported}

  defp ensure_psd2_connection(%BankConnection{provider: provider}) do
    cond do
      not Finance.Banking.psd2_enabled?() -> {:error, :psd2_disabled}
      provider == PaymentSource.impl().provider() -> :ok
      true -> {:error, :not_a_psd2_connection}
    end
  end

  defp ensure_fints_connection(%BankConnection{provider: "fints"}), do: :ok
  defp ensure_fints_connection(_connection), do: {:error, :not_a_fints_connection}

  defp fints_profile(%BankConnection{metadata: %{"profile" => profile}})
       when is_binary(profile) and profile != "",
       do: {:ok, profile}

  defp fints_profile(_connection), do: {:error, :missing_fints_profile}

  defp do_send_fints(scope, order, account, connection, profile, opts) do
    sent_at = DateTime.utc_now() |> DateTime.truncate(:second)
    params = fints_transfer_params(order, account)

    with :ok <- claim_draft(order) do
      case Finance.Banking.transfer_fints(scope, profile, params, opts) do
        {:ok, result} ->
          order = mark_fints_sent(order, result, connection, sent_at)
          remember_recipients(scope, [order])
          schedule_fints_sync(scope, profile)
          {:ok, [order]}

        {:error, reason} ->
          mark_fints_failed(order, reason, connection, sent_at)
          {:error, reason}
      end
    end
  end

  # Moves the draft out of the outbox before the bank is contacted. The TAN
  # approval can take minutes; a second send from another tab or a reloaded
  # page must not reach the bank with the same draft in the meantime.
  defp claim_draft(order) do
    {count, _} =
      from(o in PaymentOrder, where: o.id == ^order.id and o.status == "draft")
      |> Repo.update_all(set: [status: "sending", provider: "fints"])

    if count == 1, do: :ok, else: {:error, :not_a_draft}
  end

  defp fints_transfer_params(order, account) do
    %{
      account_iban: account.iban,
      creditor_iban: order.creditor_iban,
      creditor_bic: order.creditor_bic,
      creditor_name: order.creditor_name,
      amount: order.amount,
      remittance: order.remittance,
      end_to_end_id: order.end_to_end_id,
      requested_execution_date: fints_execution_date(order.requested_execution_date),
      instant: PaymentOrder.instant?(order),
      internal: PaymentOrder.internal?(order)
    }
  end

  # A date after today makes FinTS send a scheduled transfer (HKCSE), which
  # needs at least one day lead time. Today or a past date (e.g. a standing
  # order draft sent on its due date) means "execute now".
  defp fints_execution_date(nil), do: nil

  defp fints_execution_date(date) do
    if Date.after?(date, berlin_today()), do: date
  end

  defp berlin_today,
    do: "Europe/Berlin" |> DateTime.now!(Tzdata.TimeZoneDatabase) |> DateTime.to_date()

  defp schedule_fints_sync(scope, profile) do
    %{"user_id" => scope.user.id, "profile" => profile}
    |> FintsSyncWorker.new(schedule_in: 60)
    |> Oban.insert()
  end

  defp mark_fints_sent(order, result, connection, sent_at) do
    status = result["status"] || "unknown"

    order
    |> PaymentOrder.provider_changeset(%{
      provider: connection.provider,
      bank_connection_id: connection.id,
      aspsp_name: connection.aspsp_name,
      aspsp_country: connection.aspsp_country,
      provider_payment_id: result["bank_reference"] || result["fi_id"],
      status: status,
      status_reason: result["status_reason"],
      final_status: fints_final_status?(status),
      raw: result,
      sent_at: sent_at
    })
    |> Repo.update!()
    |> Repo.preload([:account, :target_account])
  end

  defp mark_fints_failed(order, reason, connection, sent_at) do
    order
    |> PaymentOrder.provider_changeset(%{
      provider: connection.provider,
      bank_connection_id: connection.id,
      aspsp_name: connection.aspsp_name,
      aspsp_country: connection.aspsp_country,
      status: "failed",
      status_reason: fints_failure_reason(reason),
      final_status: true,
      sent_at: sent_at
    })
    |> Repo.update!()
  end

  # A compact, user-readable reason instead of the raw term: challenges carry
  # base64 images and bank data that do not belong into the database.
  defp fints_failure_reason({:bank, responses}) when is_list(responses) do
    Enum.map_join(responses, "; ", fn response ->
      [response[:code], response[:text]] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
    end)
  end

  defp fints_failure_reason(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp fints_failure_reason({tag, detail}) when is_atom(tag) and is_atom(detail),
    do: "#{tag}: #{detail}"

  defp fints_failure_reason({tag, _detail}) when is_atom(tag), do: Atom.to_string(tag)

  defp fints_failure_reason(reason), do: inspect(reason, limit: 10, printable_limit: 200)

  defp fints_final_status?(status), do: status in ~w(rejected error aborted revoked booked)

  # The FinTS helper cannot send a transfer without remittance information.
  # Asking for it in the form beats failing with {:missing_param, :remittance}
  # once the draft is sent.
  defp require_fints_remittance(changeset, account) do
    case connection_for(account) do
      %BankConnection{provider: "fints"} ->
        Ecto.Changeset.validate_required(changeset, :remittance,
          message: "wird für Überweisungen per FinTS benötigt"
        )

      _ ->
        changeset
    end
  end

  defp connection_for(%Account{bank_connection_id: nil}), do: nil
  defp connection_for(%Account{bank_connection_id: id}), do: Repo.get(BankConnection, id)

  defp order_connection(%PaymentOrder{bank_connection_id: nil}), do: nil

  defp order_connection(%PaymentOrder{bank_connection_id: id}) do
    Repo.get(BankConnection, id)
  end

  defp find_matching_transaction(order, opts) do
    sent_date = date_of(order.sent_at || order.inserted_at)
    window_days = opts[:window_days] || 14
    claimed = claimed_transaction_ids(order)

    from(t in Transaction,
      where:
        t.user_id == ^order.user_id and t.account_id == ^order.account_id and
          t.iban == ^order.creditor_iban and
          t.booking_date >= ^sent_date and
          t.booking_date <= ^Date.add(sent_date, window_days),
      order_by: [desc: t.booking_date, desc: t.id]
    )
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(claimed, &1.id))
    |> Enum.find(fn transaction ->
      Decimal.equal?(transaction.amount, Decimal.negate(order.amount))
    end)
  end

  # Two identical transfers may match the same booking by date, amount and
  # creditor. Only one order may claim a transaction; the other stays open
  # until its own booking appears.
  defp claimed_transaction_ids(order) do
    from(o in PaymentOrder,
      where: o.user_id == ^order.user_id and o.id != ^order.id and not is_nil(o.raw),
      select: o.raw
    )
    |> Repo.all()
    |> Enum.map(& &1["reconciled_transaction_id"])
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  defp date_of(%DateTime{} = datetime), do: DateTime.to_date(datetime)
  defp date_of(%NaiveDateTime{} = datetime), do: NaiveDateTime.to_date(datetime)

  defp mark_reconciled(order, transaction) do
    raw =
      (order.raw || %{})
      |> Map.put("reconciled_transaction_id", transaction.id)
      |> Map.put("reconciled_external_id", transaction.external_id)

    order
    |> PaymentOrder.provider_changeset(%{
      status: "booked",
      final_status: true,
      raw: raw
    })
    |> Repo.update!()
  end

  defp fetch_draft(%Scope{} = scope, %PaymentOrder{} = order) do
    case Repo.get_by(PaymentOrder, id: order.id, user_id: scope.user.id) do
      nil ->
        {:error, :draft_not_found}

      %PaymentOrder{} = order ->
        if PaymentOrder.draft?(order), do: {:ok, order}, else: {:error, :not_a_draft}
    end
  end

  defp preload_account({:ok, order}),
    do: {:ok, Repo.preload(order, [:account, :target_account])}

  defp preload_account(error), do: error

  defp owned_account(%Scope{} = scope, attrs) do
    with {:ok, id} <- account_id(attrs),
         %Account{} = account <-
           Repo.get_by(Account, id: id, user_id: scope.user.id) do
      {:ok, account}
    else
      nil -> {:error, :account_not_found}
      {:error, _} = error -> error
    end
  end

  defp payable_account(%Scope{} = scope, attrs) do
    with {:ok, account} <- owned_account(scope, attrs) do
      connection =
        account.bank_connection_id &&
          Repo.get(BankConnection, account.bank_connection_id)

      cond do
        is_nil(account.iban) ->
          {:error, :missing_iban}

        is_nil(connection) or connection.status != "active" ->
          {:error, :no_bank_connection}

        true ->
          {:ok, account, connection}
      end
    end
  end

  defp account_id(attrs) do
    case Map.get(attrs, "account_id") || Map.get(attrs, :account_id) do
      nil -> {:error, :missing_account}
      "" -> {:error, :missing_account}
      id when is_integer(id) -> {:ok, id}
      id when is_binary(id) -> {:ok, String.to_integer(id)}
    end
  end

  ## Internal transfers

  # A transfer between own accounts is a separate payment type. The target
  # account is the source of truth for payee name and IBAN, so the user does
  # not type them; switching back to a regular transfer clears the link.
  defp resolve_internal_transfer(%Scope{} = scope, %Account{} = account, attrs) do
    type = payment_type(attrs)

    if type in ["INTERNAL", "INST_INTERNAL"] do
      with {:ok, target} <- internal_target(scope, attrs),
           :ok <- ensure_distinct_accounts(account, target),
           :ok <- ensure_target_iban(target),
           :ok <- ensure_target_owner(target) do
        {:ok,
         attrs
         |> put_attr(:payment_type, type)
         |> put_attr(:target_account_id, target.id)
         |> put_attr(:creditor_name, String.trim(target.owner))
         |> put_attr(:creditor_iban, target.iban)
         |> put_attr(:creditor_bic, nil)}
      end
    else
      {:ok, put_attr(attrs, :target_account_id, nil)}
    end
  end

  defp internal_target(%Scope{} = scope, attrs) do
    with {:ok, id} <- target_account_id(attrs) do
      case Repo.get_by(Account, id: id, user_id: scope.user.id) do
        nil -> {:error, :target_account_not_found}
        %Account{} = target -> {:ok, target}
      end
    end
  end

  defp target_account_id(attrs) do
    case Map.get(attrs, "target_account_id") || Map.get(attrs, :target_account_id) do
      nil -> {:error, :missing_target_account}
      "" -> {:error, :missing_target_account}
      id when is_integer(id) -> {:ok, id}
      id when is_binary(id) -> {:ok, String.to_integer(id)}
    end
  end

  defp ensure_distinct_accounts(%Account{id: id}, %Account{id: id}), do: {:error, :same_account}
  defp ensure_distinct_accounts(_source, _target), do: :ok

  defp ensure_target_iban(%Account{iban: iban}) when is_binary(iban) and iban != "", do: :ok
  defp ensure_target_iban(_target), do: {:error, :target_missing_iban}

  # The bank requires the account holder's name. MoneyMoney aborts with the
  # same hint when it is missing on the target account (§8.4.1).
  defp ensure_target_owner(%Account{owner: owner}) when is_binary(owner) do
    if String.trim(owner) == "", do: {:error, :target_missing_owner}, else: :ok
  end

  defp ensure_target_owner(_target), do: {:error, :target_missing_owner}

  defp payment_type(attrs),
    do: Map.get(attrs, "payment_type") || Map.get(attrs, :payment_type)

  defp put_attr(attrs, key, value) do
    attrs
    |> Map.delete(key)
    |> Map.delete(Atom.to_string(key))
    |> Map.put(Atom.to_string(key), value)
  end

  defp normalize_id(id) when is_integer(id), do: id
  defp normalize_id(id) when is_binary(id), do: String.to_integer(id)

  defp presence(nil), do: {:error, :unknown_state}
  defp presence(""), do: {:error, :unknown_state}
  defp presence(value) when is_binary(value), do: {:ok, value}

  defp redirect_url do
    Application.get_env(:finance, :enable_banking, [])[:payments_redirect_url] ||
      "http://localhost:4000/payments/callback"
  end

  defp random_state do
    :crypto.strong_rand_bytes(32)
    |> Base.url_encode64(padding: false)
  end
end
