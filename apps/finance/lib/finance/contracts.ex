defmodule Finance.Contracts do
  @moduledoc """
  Curated recurring agreements — see `Finance.Contract` for why they exist
  alongside automatic subscription detection.

  Membership is explicit: a booking belongs to a contract because the user
  said so. What the contract *derives* is the counterparty of the first
  booking assigned to it, which then feeds `suggestions/2` — so assigning one
  Allianz booking immediately offers the other Allianz bookings, and the user
  accepts or ignores them.

  Every membership change clears `last_analyzed_at`, which puts the contract
  back into the queue that `Finance.Contracts.Actions.AnalyzeContracts`
  works off.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.Contract
  alias Finance.Contracts.PriceAlert
  alias Finance.Contracts.PriceHistory
  alias Finance.Notifier
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions
  alias Finance.Transactions.SubscriptionDetector

  @topic_prefix "contracts:"

  def subscribe(%Scope{} = scope) do
    Phoenix.PubSub.subscribe(Finance.PubSub, topic(scope.user.id))
  end

  def broadcast(user_id, message) do
    Phoenix.PubSub.broadcast(Finance.PubSub, topic(user_id), message)
  end

  defp topic(user_id), do: @topic_prefix <> to_string(user_id)

  ## Reads

  @doc """
  All contracts of the user, most recently changed first, with their
  bookings preloaded in chronological order.
  """
  def list_contracts(%Scope{} = scope) do
    Contract
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> preload(transactions: ^ordered_transactions())
    |> Repo.all()
  end

  def get_contract!(%Scope{} = scope, id) do
    Contract
    |> where(user_id: ^scope.user.id)
    |> preload(transactions: ^ordered_transactions())
    |> Repo.get!(id)
  end

  defp ordered_transactions do
    from t in Transaction, order_by: [asc: t.booking_date, asc: t.id]
  end

  def change_contract(%Contract{} = contract, attrs \\ %{}),
    do: Contract.changeset(contract, attrs)

  @doc """
  Price development of `contract`'s bookings. Computed on demand — the
  persisted fields on the contract are the agent's summary for list views,
  this is the full series for the detail view.
  """
  def price_history(%Contract{transactions: transactions}) when is_list(transactions),
    do: PriceHistory.analyze(transactions)

  @doc """
  Bookings that share the contract's counterparty but aren't assigned yet.

  Matching runs over the transaction text search and is then narrowed by the
  derived counterparty, so a contract for "Allianz" doesn't pull in a booking
  that merely mentions Allianz in its purpose line.
  """
  def suggestions(%Scope{}, %Contract{counterparty: nil}), do: []

  def suggestions(%Scope{} = scope, %Contract{} = contract) do
    assigned = MapSet.new(contract.transactions, & &1.id)

    scope
    |> Transactions.list_transactions(search: contract.counterparty)
    |> Enum.reject(&MapSet.member?(assigned, &1.id))
    |> Enum.filter(
      &(SubscriptionDetector.grouping_key(&1) ==
          SubscriptionDetector.normalize_counterparty(contract.counterparty))
    )
    |> Enum.sort_by(& &1.booking_date, {:asc, Date})
  end

  @doc """
  Free-text search for bookings to assign, excluding those already in
  `contract`. Capped because this feeds a picker, not a report.
  """
  def search_assignable(%Scope{} = scope, %Contract{} = contract, term)
      when is_binary(term) do
    assigned = MapSet.new(contract.transactions, & &1.id)

    case String.trim(term) do
      "" ->
        []

      trimmed ->
        scope
        |> Transactions.list_transactions(search: trimmed)
        |> Enum.reject(&MapSet.member?(assigned, &1.id))
        |> Enum.take(25)
    end
  end

  ## Writes

  def create_contract(%Scope{} = scope, attrs) do
    %Contract{user_id: scope.user.id}
    |> Contract.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, contract} ->
        broadcast(scope.user.id, {:contract_created, contract.id})
        {:ok, get_contract!(scope, contract.id)}

      error ->
        error
    end
  end

  def update_contract(%Scope{} = scope, %Contract{} = contract, attrs) do
    contract
    |> Contract.changeset(attrs)
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        broadcast(scope.user.id, {:contract_updated, updated.id})
        {:ok, get_contract!(scope, updated.id)}

      error ->
        error
    end
  end

  def delete_contract(%Scope{} = scope, %Contract{} = contract) do
    result = Repo.delete(contract)
    if match?({:ok, _}, result), do: broadcast(scope.user.id, {:contract_deleted, contract.id})
    result
  end

  @doc """
  Assigns `transaction_id` to `contract`.

  On the first assignment the contract adopts that booking's counterparty,
  which is what makes `suggestions/2` useful without any extra input. Later
  assignments leave it alone — the user may well be pulling in a booking
  whose payee text differs, and overwriting would break the suggestions.

  Idempotent: assigning the same booking twice is a no-op.
  """
  def add_transaction(%Scope{} = scope, %Contract{} = contract, transaction_id) do
    with {:ok, transaction} <- fetch_owned_transaction(scope, transaction_id) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.insert_all(
        "contract_transactions",
        [%{contract_id: contract.id, transaction_id: transaction.id, inserted_at: now}],
        on_conflict: :nothing
      )

      maybe_adopt_counterparty(contract, transaction)
      {:ok, requeue(scope, contract)}
    end
  end

  @doc """
  Assigns every current suggestion in one go — the "und die anderen auch"
  action after the first booking established the counterparty.
  Returns the updated contract and how many were added.
  """
  def add_suggestions(%Scope{} = scope, %Contract{} = contract) do
    ids = scope |> suggestions(contract) |> Enum.map(& &1.id)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    entries =
      Enum.map(ids, &%{contract_id: contract.id, transaction_id: &1, inserted_at: now})

    {added, _} = Repo.insert_all("contract_transactions", entries, on_conflict: :nothing)

    {:ok, requeue(scope, contract), added}
  end

  def remove_transaction(%Scope{} = scope, %Contract{} = contract, transaction_id) do
    from(ct in "contract_transactions",
      where: ct.contract_id == ^contract.id and ct.transaction_id == ^transaction_id
    )
    |> Repo.delete_all()

    {:ok, requeue(scope, contract)}
  end

  defp fetch_owned_transaction(%Scope{} = scope, id) do
    case Repo.get_by(Transaction, id: id, user_id: scope.user.id) do
      nil -> {:error, :not_found}
      transaction -> {:ok, transaction}
    end
  end

  defp maybe_adopt_counterparty(%Contract{counterparty: nil} = contract, transaction) do
    case SubscriptionDetector.counterparty(transaction) do
      nil ->
        :ok

      counterparty ->
        contract
        |> Ecto.Changeset.change(counterparty: counterparty)
        |> Repo.update!()

        :ok
    end
  end

  defp maybe_adopt_counterparty(_contract, _transaction), do: :ok

  # Membership changed, so the stored analysis is stale. Clearing
  # `last_analyzed_at` re-enqueues the contract and kicks the agent.
  defp requeue(%Scope{} = scope, %Contract{} = contract) do
    Repo.get!(Contract, contract.id)
    |> Ecto.Changeset.change(last_analyzed_at: nil)
    |> Repo.update!()

    analyze_pending_async(scope)
    get_contract!(scope, contract.id)
  end

  ## Analysis queue

  @doc """
  Contracts awaiting analysis (`last_analyzed_at IS NULL`), oldest first.
  """
  def list_pending(%Scope{} = scope, opts \\ []) do
    Contract
    |> where([c], c.user_id == ^scope.user.id and is_nil(c.last_analyzed_at))
    |> order_by(asc: :id)
    |> maybe_limit(opts[:limit])
    |> preload(transactions: ^ordered_transactions())
    |> Repo.all()
  end

  defp maybe_limit(query, nil), do: query
  defp maybe_limit(query, limit), do: limit(query, ^limit)

  def count_pending(%Scope{} = scope) do
    Contract
    |> where([c], c.user_id == ^scope.user.id and is_nil(c.last_analyzed_at))
    |> Repo.aggregate(:count)
  end

  @doc """
  Re-enqueues every contract of the user and triggers the agent. Backs the
  "alle neu prüfen" action.
  """
  def queue_all(%Scope{} = scope) do
    {count, _} =
      Contract
      |> where(user_id: ^scope.user.id)
      |> Repo.update_all(set: [last_analyzed_at: nil])

    analyze_pending_async(scope)
    count
  end

  @doc """
  Runs the price analysis for one contract, persists the summary, and sends a
  price alert when the newest booking moved the price.
  """
  def analyze(%Scope{} = scope, %Contract{} = contract) do
    # Read the bookings and store the result under one write lock. A booking
    # assigned meanwhile waits for it and then re-queues the contract; without
    # the lock, a result computed from the older bookings would mark the
    # contract analyzed and the new booking would never be analyzed.
    Repo.transaction(
      fn ->
        contract = get_contract!(scope, contract.id)
        result = PriceHistory.analyze(contract.transactions)
        alert? = alert?(contract, result)

        contract
        |> Contract.analysis_changeset(%{
          last_analyzed_at: DateTime.utc_now() |> DateTime.truncate(:second),
          cadence: result.cadence && to_string(result.cadence),
          occurrences: result.occurrences,
          latest_amount: result.latest_amount,
          previous_amount: result.previous_amount,
          latest_delta_pct: result.latest_delta_pct,
          trend: to_string(result.trend),
          notified_transaction_id:
            if(alert?,
              do: latest_transaction_id(contract),
              else: contract.notified_transaction_id
            )
        })
        |> Repo.update()
        |> case do
          {:ok, updated} -> {updated, alert? && result}
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end,
      mode: :immediate
    )
    |> case do
      {:ok, {updated, alert_result}} ->
        # Persist first, then notify: if delivery fails we lose one message,
        # whereas notifying first and failing to persist would re-send it on
        # every later analysis run. Silence beats a notification loop.
        if alert_result, do: Notifier.notify(PriceAlert.message(updated, alert_result))
        broadcast(scope.user.id, {:contract_analyzed, updated.id})
        {:ok, updated}

      error ->
        error
    end
  end

  # Alert on a *price move tied to a booking we haven't reported yet*.
  #
  # Keying on the newest booking rather than on the trend value is what makes
  # `queue_all/1` safe: re-analyzing an unchanged contract finds the same
  # newest booking and stays quiet. A genuinely new payment always has a new
  # id, so it always gets through.
  defp alert?(%Contract{} = contract, %{trend: trend}) when trend in [:rising, :falling] do
    latest = latest_transaction_id(contract)
    latest != nil and latest != contract.notified_transaction_id
  end

  defp alert?(_contract, _result), do: false

  # `transactions` is preloaded in booking-date order, so the last one is the
  # newest — the booking an alert would be about.
  defp latest_transaction_id(%Contract{transactions: transactions}) when is_list(transactions) do
    case List.last(transactions) do
      nil -> nil
      transaction -> transaction.id
    end
  end

  @doc """
  Fire-and-forget trigger for the analysis agent. No-op when the agent isn't
  running, or when `:auto_analyze_contracts` is disabled — tests set that so
  the agent doesn't run outside the SQL sandbox (same switch style as
  `:auto_classify_on_import`).
  """
  def analyze_pending_async(%Scope{} = scope) do
    alias Finance.Contracts.ContractAgent

    if Application.get_env(:finance, :auto_analyze_contracts, true) do
      # `data` becomes the action's params verbatim, so the keys must be atoms —
      # the NimbleOptions schema on AnalyzeContracts won't match string keys.
      signal =
        Jido.Signal.new!(%{
          type: "analyze_contracts",
          source: "/finance/contracts",
          data: %{user_id: scope.user.id}
        })

      case Finance.Jido.whereis(ContractAgent.id()) do
        pid when is_pid(pid) -> Jido.AgentServer.cast(pid, signal)
        _ -> :ok
      end
    else
      :ok
    end
  end
end
