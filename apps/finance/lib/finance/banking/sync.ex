defmodule Finance.Banking.Sync do
  @moduledoc """
  Pulls balances and transactions for one bank connection and writes them into
  the local ledger.

  Idempotency has two layers:

    1. Provider transactions carry an `external_id`; the unique index on
       `(account_id, external_id)` makes a repeated sync a no-op.
    2. Rows that already exist from a CSV import have no `external_id`. Before
       inserting, the sync tries to *adopt* such a row when date, amount and
       counterparty/purpose match exactly once. Adopting preserves the user's
       category, notes, tags and splits instead of creating a duplicate.
    3. A bank may hand out a new reference for a booking it already delivered.
       When an incoming row is unknown, an existing row of the same account
       whose reference is missing from this fetch, although the fetch covers
       its booking date, and that matches date, amount, currency, names and
       purpose exactly is *re-keyed* to the new reference instead.

  Syncs are incremental: the first run fetches 90 days, every later run
  re-fetches the last 7 days to catch late bookings and pending → booked
  transitions. The dedup layers make the overlap harmless.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Finance.Account
  alias Finance.Accounts.{Scope, User}
  alias Finance.Banking.AccountBalance
  alias Finance.Banking.BankConnection
  alias Finance.Banking.Mapper
  alias Finance.Banking.Source
  alias Finance.CapitalIncomes
  alias Finance.Merchants.Assignments
  alias Finance.Notifications
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions

  @overlap_days 7
  @initial_history_days 90
  @max_pages 100

  @provider_fields ~w(
    booking_date
    value_date
    status
    payer
    payee
    purpose
    transaction_type
    iban
    amount
    creditor_id
    mandate_reference
    customer_reference
    end_to_end_reference
    purpose_code
    currency
    original_amount
    original_currency
    exchange_rate
    raw
  )a

  @doc """
  Syncs one connection. Returns:

    * `{:ok, counts}` — success (also for a missing or inactive connection)
    * `{:discard, reason}` — unrecoverable (e.g. consent expired); Oban must
      not retry
    * `{:error, reasons}` — transient; Oban should retry
  """
  def run(connection_id) when is_integer(connection_id) do
    provider = Source.impl().provider()

    case Repo.get(BankConnection, connection_id) do
      nil ->
        {:ok, :missing}

      %BankConnection{status: status} when status != "active" ->
        {:ok, :skipped}

      # Direct web-login and FinTS connections have their own sync flows; the
      # PSD2 API must never see them (their external ids are not provider ids).
      %BankConnection{provider: connection_provider} when connection_provider != provider ->
        {:ok, :skipped}

      connection ->
        connection
        |> Repo.preload(:accounts)
        |> sync_connection()
    end
  end

  # Announces start and end so open pages can show a running sync; the end is
  # announced in `after` so a crash does not leave a sync shown as running.
  defp sync_connection(connection) do
    Finance.Banking.broadcast(connection.user_id, {:banking_sync_started, connection.id})

    try do
      do_sync_connection(connection)
    after
      broadcast(connection)
    end
  end

  defp do_sync_connection(connection) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    date_from = date_from(connection)

    results = Enum.map(connection.accounts, &sync_account(&1, date_from))
    errors = for {:error, reason} <- results, do: reason
    counts = Enum.reduce(results, empty_counts(), &merge_result/2)

    cond do
      errors == [] ->
        update_connection(connection, %{last_synced_at: now, last_error: nil})
        sync_capital_incomes(connection)
        announce(connection, counts)
        {:ok, counts}

      Enum.any?(errors, &auth_error?/1) ->
        reason = Enum.find(errors, &auth_error?/1)
        update_connection(connection, %{last_error: inspect(reason), status: "expired"})
        {:discard, reason}

      Enum.any?(errors, &rate_limited?/1) ->
        update_connection(connection, %{last_error: "Rate limit erreicht; später erneut"})
        {:rate_limited, errors}

      true ->
        update_connection(connection, %{last_error: format_errors(errors)})
        {:error, errors}
    end
  end

  # Booked transactions can carry dividends and interest; recognise them once
  # the connection synced, so reading the tax report never writes.
  defp sync_capital_incomes(%BankConnection{user_id: user_id}) do
    case Repo.get(User, user_id) do
      %User{} = user -> CapitalIncomes.sync(Scope.for_user(user))
      nil -> :ok
    end
  end

  defp sync_account(%Account{external_id: nil}, _date_from), do: {:ok, empty_counts()}

  defp sync_account(account, date_from) do
    balance_result = sync_balances(account)
    transactions_result = sync_transactions(account, date_from)

    case {balance_result, transactions_result} do
      {{:ok, _}, {:ok, counts}} -> {:ok, counts}
      {{:error, reason}, _} -> {:error, reason}
      {_, {:error, reason}} -> {:error, reason}
    end
  end

  ## Balances

  defp sync_balances(account) do
    with {:ok, body} <- Source.impl().fetch_balances(account.external_id) do
      balances = Mapper.balances(body)

      if is_nil(balances.booked) and is_nil(balances.available) do
        {:ok, :empty}
      else
        write_balance(account, balances)
      end
    end
  end

  defp write_balance(account, balances) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      attrs =
        %{balance_date: Date.utc_today(), balance_updated_at: now}
        |> maybe_put(:balance, balances.booked)
        |> maybe_put(:available_balance, balances.available)
        |> maybe_put(:currency, balances.currency)

      {:ok, account} =
        account
        |> Account.banking_changeset(attrs)
        |> Repo.update()

      %AccountBalance{account_id: account.id}
      |> AccountBalance.changeset(%{
        balance: balances.booked,
        available_balance: balances.available,
        currency: balances.currency || account.currency,
        captured_at: now
      })
      |> Repo.insert(on_conflict: :nothing, conflict_target: [:account_id, :captured_at])

      :ok
    end)
  end

  ## Transactions

  defp sync_transactions(account, date_from) do
    fetch_pages(account, date_from, nil, 1, empty_counts())
  end

  defp fetch_pages(_account, _date_from, _key, page, _counts) when page > @max_pages do
    {:error, :too_many_pages}
  end

  defp fetch_pages(account, date_from, key, page, counts) do
    opts = [date_from: Date.to_iso8601(date_from), continuation_key: key]

    with {:ok, %{transactions: transactions, continuation_key: next}} <-
           Source.impl().fetch_transactions(account.external_id, opts),
         {:ok, page_counts} <- upsert_transactions(account, transactions) do
      counts = merge_counts(counts, page_counts)

      cond do
        is_nil(next) or next == "" -> {:ok, counts}
        next == key -> {:error, :pagination_loop}
        true -> fetch_pages(account, date_from, next, page + 1, counts)
      end
    end
  end

  defp upsert_transactions(_account, []), do: {:ok, empty_counts()}

  defp upsert_transactions(account, transactions) do
    attrs = Enum.map(transactions, &Mapper.transaction_attrs(&1, account))
    upsert_attrs(account, attrs)
  end

  @doc """
  Upserts already-normalized transaction attrs (provider JSON → attrs is done
  by the caller). Used by both the PSD2 sync and the FinTS importer.

  Options:

    * `:replace_pending` – delete the account's current pending rows first;
      the importer uses this when the payload contains the bank's complete
      pending list

  Returns `{:ok, %{inserted:, updated:, adopted:, skipped:}}`.
  """
  def upsert_attrs(account, attrs, opts \\ [])

  def upsert_attrs(account, [], opts) do
    if opts[:replace_pending], do: delete_pending(account)
    {:ok, empty_counts()}
  end

  def upsert_attrs(account, attrs, opts) do
    {attrs, skipped} = Enum.split_with(attrs, &valid_attrs?/1)
    warn_skipped(account, skipped)
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    Repo.transaction(fn ->
      if opts[:replace_pending], do: delete_pending(account)

      external_ids = Enum.map(attrs, & &1.external_id)

      existing =
        Repo.all(
          from(t in Transaction,
            where: t.account_id == ^account.id and t.external_id in ^external_ids
          )
        )
        |> Map.new(&{&1.external_id, &1})

      candidates = load_candidates(account, attrs)
      replaced = load_replaced_references(account, attrs, external_ids)

      {inserts, updated, adopted, _used} =
        Enum.reduce(attrs, {[], 0, 0, MapSet.new()}, fn attr, {inserts, updated, adopted, used} ->
          case Map.get(existing, attr.external_id) do
            %Transaction{} = transaction ->
              update_existing(transaction, attr, now)
              {inserts, updated + 1, adopted, used}

            nil ->
              case find_candidate(candidates, attr, used) do
                %Transaction{} = transaction ->
                  adopt_candidate(transaction, attr, now)
                  {inserts, updated, adopted + 1, MapSet.put(used, transaction.id)}

                nil ->
                  case find_replaced(replaced, attr, used) do
                    %Transaction{} = transaction ->
                      adopt_candidate(transaction, attr, now)
                      {inserts, updated + 1, adopted, MapSet.put(used, transaction.id)}

                    nil ->
                      {[insert_row(attr, now) | inserts], updated, adopted, used}
                  end
              end
          end
        end)

      inserted = bulk_insert(inserts)

      %{
        inserted: inserted,
        updated: updated,
        adopted: adopted,
        skipped: length(skipped)
      }
    end)
  end

  defp delete_pending(account) do
    Repo.delete_all(
      from(t in Transaction,
        where: t.account_id == ^account.id and t.status in ["PDNG", "Vorgemerkt"]
      )
    )
  end

  defp valid_attrs?(%{amount: %Decimal{}, booking_date: %Date{}, external_id: external_id})
       when is_binary(external_id),
       do: true

  defp valid_attrs?(_), do: false

  # Bookings without amount, booking date or id cannot be stored. Say so,
  # with the missing fields per booking, but no values: a client that reads
  # a field wrong (e.g. a date format) otherwise loses every booking quietly.
  defp warn_skipped(_account, []), do: :ok

  defp warn_skipped(account, skipped) do
    missing =
      skipped
      |> Enum.flat_map(&missing_fields/1)
      |> Enum.frequencies()

    Logger.warning(
      "Sync: dropped #{length(skipped)} booking(s) of account #{account.id} " <>
        "without required fields: #{inspect(missing)}"
    )
  end

  defp missing_fields(attrs) do
    [
      {:amount, match?(%Decimal{}, attrs[:amount])},
      {:booking_date, match?(%Date{}, attrs[:booking_date])},
      {:external_id, is_binary(attrs[:external_id])}
    ]
    |> Enum.reject(fn {_field, present?} -> present? end)
    |> Enum.map(fn {field, _present?} -> field end)
  end

  defp update_existing(transaction, attr, now) do
    fields =
      attr
      |> Map.take(@provider_fields)
      |> Map.put(:updated_at, now)
      |> Map.to_list()

    Repo.update_all(from(t in Transaction, where: t.id == ^transaction.id), set: fields)
  end

  defp adopt_candidate(transaction, attr, now) do
    fields =
      attr
      |> Map.take(@provider_fields)
      |> Map.put(:external_id, attr.external_id)
      |> Map.put(:updated_at, now)
      |> Map.to_list()

    Repo.update_all(from(t in Transaction, where: t.id == ^transaction.id), set: fields)
  end

  defp insert_row(attr, now) do
    attr
    |> Map.take(@provider_fields ++ [:user_id, :account_id, :external_id])
    |> Map.put(:inserted_at, now)
    |> Map.put(:updated_at, now)
  end

  defp bulk_insert([]), do: 0

  defp bulk_insert(rows) do
    {count, _} = Repo.insert_all(Transaction, rows, on_conflict: :nothing)
    count
  end

  ## CSV reconciliation

  # Only rows without an external id can be adopted. Restricting the query to
  # the batch's date range keeps it cheap; the maps are only consulted for
  # provider rows that are not already known.
  defp load_candidates(_account, []), do: {%{}, %{}}

  defp load_candidates(account, attrs) do
    dates = attrs |> Enum.map(& &1.booking_date) |> Enum.reject(&is_nil/1)

    case dates do
      [] ->
        {%{}, %{}}

      _ ->
        min = Enum.min_by(dates, &Date.to_iso8601/1)
        max = Enum.max_by(dates, &Date.to_iso8601/1)

        from(t in Transaction,
          where:
            t.account_id == ^account.id and t.splitted == 0 and is_nil(t.external_id) and
              t.booking_date >= ^min and t.booking_date <= ^max
        )
        |> Repo.all()
        |> index_candidates()
    end
  end

  defp index_candidates(transactions) do
    Enum.reduce(transactions, {%{}, %{}}, fn transaction, {by_payee, by_purpose} ->
      date = Date.to_iso8601(transaction.booking_date)
      amount = decimal_key(transaction.amount)
      currency = Finance.Money.default_currency(transaction.currency)

      by_payee =
        put_index(
          by_payee,
          {date, amount, currency, normalize(transaction.payee)},
          transaction
        )

      by_purpose =
        put_index(
          by_purpose,
          {date, amount, currency, normalize(transaction.purpose)},
          transaction
        )

      {by_payee, by_purpose}
    end)
  end

  defp put_index(index, {_date, _amount, _currency, nil}, _transaction), do: index

  defp put_index(index, key, transaction) do
    Map.update(index, key, [transaction], &[transaction | &1])
  end

  defp find_candidate({by_payee, by_purpose}, attr, used) do
    date = Date.to_iso8601(attr.booking_date)
    amount = decimal_key(attr.amount)
    currency = Finance.Money.default_currency(attr.currency)

    matches =
      [
        Map.get(by_payee, {date, amount, currency, normalize(attr.payee)}),
        Map.get(by_purpose, {date, amount, currency, normalize(attr.purpose)})
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)
      |> Enum.reject(&MapSet.member?(used, &1.id))
      |> Enum.uniq_by(& &1.id)

    case matches do
      [transaction] -> transaction
      _ -> nil
    end
  end

  ## Replaced bank references

  # Real case: comdirect delivered a Saturday booking dated the coming Monday
  # with one reference and the next day the very same booking with another,
  # which left two identical rows. A row is only re-keyed when the bank no
  # longer lists its reference although this fetch covers its booking date —
  # two genuinely identical bookings both keep arriving with their own
  # reference and therefore stay apart. MoneyMoney imports keep their ids so
  # a later MoneyMoney import still recognises its rows.
  defp load_replaced_references(_account, [], _external_ids), do: %{}

  defp load_replaced_references(account, attrs, external_ids) do
    dates = Enum.map(attrs, & &1.booking_date)
    min = Enum.min_by(dates, &Date.to_iso8601/1)
    max = Enum.max_by(dates, &Date.to_iso8601/1)

    from(t in Transaction,
      where:
        t.account_id == ^account.id and t.splitted == 0 and not is_nil(t.external_id) and
          t.external_id not in ^external_ids and not like(t.external_id, "moneymoney:%") and
          t.booking_date >= ^min and t.booking_date <= ^max
    )
    |> Repo.all()
    |> Enum.group_by(&replaced_key/1)
  end

  defp find_replaced(replaced, attr, used) do
    case replaced
         |> Map.get(replaced_key(attr), [])
         |> Enum.reject(&MapSet.member?(used, &1.id)) do
      [transaction] -> transaction
      _ -> nil
    end
  end

  defp replaced_key(row) do
    {Date.to_iso8601(row.booking_date), decimal_key(row.amount),
     Finance.Money.default_currency(Map.get(row, :currency)), normalize(Map.get(row, :payee)),
     normalize(Map.get(row, :payer)), normalize(Map.get(row, :purpose))}
  end

  # SQLite stores :decimal as REAL, so a value read back loses its trailing
  # zeros ("-42.50" → "-42.5"). Normalise before using the value as a match
  # key, otherwise a CSV row and the bank's version of the same booking never
  # compare equal.
  defp decimal_key(%Decimal{} = decimal) do
    decimal
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp normalize(nil), do: nil

  defp normalize(text) when is_binary(text) do
    case text |> String.downcase() |> String.replace(~r/\s+/, " ") |> String.trim() do
      "" -> nil
      normalized -> normalized
    end
  end

  ## Bookkeeping

  defp date_from(%BankConnection{last_synced_at: nil}) do
    Date.add(Date.utc_today(), -@initial_history_days)
  end

  defp date_from(%BankConnection{last_synced_at: last_synced_at}) do
    last_synced_at
    |> DateTime.to_date()
    |> Date.add(-@overlap_days)
  end

  defp update_connection(connection, attrs) do
    connection
    |> BankConnection.sync_changeset(attrs)
    |> Repo.update()
  end

  defp announce(connection, counts) do
    new_rows = counts.inserted + counts.adopted

    if new_rows > 0 do
      Assignments.apply_all(connection.user_id)
      Transactions.broadcast(connection.user_id, {:transactions_imported, new_rows})
      Transactions.classify_pending_async()
      Notifications.run_checks_async(connection.user_id)
    end

    :ok
  end

  defp broadcast(connection) do
    Finance.Banking.broadcast(connection.user_id, {:banking_synced, connection.id})
  end

  defp auth_error?({:enable_banking, status, _body}) when status in [401, 403], do: true
  defp auth_error?(_), do: false

  defp rate_limited?({:enable_banking, 429, _body}), do: true
  defp rate_limited?(_), do: false

  defp format_errors(errors) do
    errors
    |> Enum.map(&inspect/1)
    |> Enum.join("; ")
    |> String.slice(0, 1_000)
  end

  defp empty_counts, do: %{inserted: 0, updated: 0, adopted: 0, skipped: 0}

  defp merge_result({:ok, counts}, acc), do: merge_counts(acc, counts)
  defp merge_result({:error, _reason}, acc), do: acc

  defp merge_counts(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
