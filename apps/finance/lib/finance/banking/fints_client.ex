defmodule Finance.Banking.FinTSClient do
  @moduledoc """
  Native FinTS client facade for the `finance` app.

  Talks to the bank through the `fints` app for setup, sync (including the
  bank's standing orders), transfers and statement PDFs. The profile name stays in `metadata["profile"]`; system id,
  BPD/UPD and versions live in `fints_states`.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Banking.{BankConnection, FinTSState, LedgerImport, PinCache}
  alias Finance.Repo
  alias FinTS.{Depots, Dialog, Params, Statements, Sync}

  @history_days 360

  @doc "PIN cache key for the native FinTS profile."
  def pin_key(%Scope{user: user}, profile), do: {user.id, profile}

  @doc "Whether a PIN for `profile` is cached."
  @spec pin_cached?(Scope.t(), String.t()) :: boolean()
  def pin_cached?(%Scope{} = scope, profile), do: PinCache.cached?(pin_key(scope, profile))

  @doc "Forgets the cached PIN for `profile`."
  @spec forget_pin(Scope.t(), String.t()) :: :ok
  def forget_pin(%Scope{} = scope, profile), do: PinCache.delete(pin_key(scope, profile))

  @doc """
  Syncs an existing native connection.

  PIN/TAN challenges go to `opts[:on_challenge]`; a cached PIN is used first.
  `opts[:history]` fetches up to that many days (maximum 360) instead of the
  incremental overlap; `true` uses 360 days.
  """
  @spec sync(Scope.t(), String.t(), keyword()) :: {:ok, LedgerImport.summary()} | {:error, term()}
  def sync(%Scope{} = scope, profile, opts \\ []) when is_binary(profile) do
    key = pin_key(scope, profile)

    with :ok <- ensure_product_id(),
         {:ok, connection, state} <- load_connection(scope, profile),
         {:ok, pin} <- pin(key, state, opts) do
      result = run_sync(scope, connection, state, pin, opts)
      finish(result, key, pin)
    end
  end

  @doc """
  Creates a native FinTS profile: synchronizes the system id, logs in, reads
  accounts and imports them. Expects atom keys: `:profile`, `:bank_code`,
  `:login`, `:server`, optional `:customer`, `:pin`, `:bank_name`,
  `:product_id`, `:product_version`, `:tan_mode`, `:days`.
  """
  @spec setup_profile(Scope.t(), map(), keyword()) ::
          {:ok, LedgerImport.summary()} | {:error, term()}
  def setup_profile(%Scope{} = scope, params, opts \\ []) do
    key = pin_key(scope, params[:profile])

    with {:ok, params} <- validate_setup(params),
         :ok <- ensure_product_id(params[:product_id]),
         {:ok, pin} <- setup_pin(params, opts) do
      result = run_setup(scope, params, pin, opts)
      finish(result, key, pin)
    end
  end

  @doc """
  Sends one native SEPA transfer.

  Uses `FinTS.Transfers` with the stored connection state. `opts[:on_challenge]`
  answers the TAN, `opts[:on_vop]` decides a name deviation (`:accept` or
  `:reject`).
  """
  @spec transfer(Scope.t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def transfer(%Scope{} = scope, profile, params, opts \\ []) when is_binary(profile) do
    key = pin_key(scope, profile)

    with :ok <- ensure_product_id(),
         {:ok, connection, state} <- load_connection(scope, profile),
         {:ok, pin} <- pin(key, state, opts) do
      result = run_transfer(connection, state, pin, params, opts)
      finish(result, key, pin)
    end
  end

  @doc """
  Deletes one scheduled transfer at the bank.

  Lists the scheduled transfers of `account_iban` (`HKCSB`) and passes them
  to `select`, which returns the one to delete as `{:ok, order}` or an error.
  The chosen order is deleted with `HKCSL` in the same dialog, because the
  bank only deletes orders from its list and checks them against their id.
  `opts[:on_challenge]` answers PIN/TAN requests.
  """
  @spec delete_scheduled_transfer(Scope.t(), String.t(), String.t(), function(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def delete_scheduled_transfer(%Scope{} = scope, profile, account_iban, select, opts \\ [])
      when is_binary(profile) and is_function(select, 1) do
    scheduled_job(scope, profile, account_iban, select, opts, fn session, order, lib_opts ->
      FinTS.ScheduledTransfers.delete(session, order, lib_opts)
    end)
  end

  @doc """
  Changes one scheduled transfer at the bank.

  Lists and selects like `delete_scheduled_transfer/5`, then sends the order
  with `changes` (`:amount`, `:requested_execution_date`, `:remittance`) as
  `HKCSA` in the same dialog, with Verification of Payee and TAN.
  `opts[:on_challenge]` and `opts[:on_vop]` answer the prompts. Returns the
  bank's result map; `"bank_reference"` is the order id after the change.
  """
  @spec change_scheduled_transfer(
          Scope.t(),
          String.t(),
          String.t(),
          function(),
          map(),
          keyword()
        ) :: {:ok, map()} | {:error, term()}
  def change_scheduled_transfer(
        %Scope{} = scope,
        profile,
        account_iban,
        select,
        changes,
        opts \\ []
      )
      when is_binary(profile) and is_function(select, 1) do
    scheduled_job(scope, profile, account_iban, select, opts, fn session, order, lib_opts ->
      FinTS.ScheduledTransfers.change(session, order, changes, lib_opts)
    end)
  end

  defp scheduled_job(scope, profile, account_iban, select, opts, job) do
    key = pin_key(scope, profile)

    with :ok <- ensure_product_id(),
         {:ok, connection, state} <- load_connection(scope, profile),
         {:ok, pin} <- pin(key, state, opts) do
      result = run_scheduled_job(connection, state, pin, account_iban, select, opts, job)
      finish(result, key, pin)
    end
  end

  defp run_scheduled_job(connection, state, pin, account_iban, select, opts, job) do
    with {:ok, session} <- open_session(connection, state, pin, opts) do
      lib_opts = library_opts(opts)

      result =
        with {:ok, orders, session} <-
               FinTS.ScheduledTransfers.list(session, account_iban, lib_opts),
             {:ok, order} <- select.(orders) do
          job.(session, order, lib_opts)
        end

      _ = close(session)

      case result do
        {:ok, value, _session} -> {:ok, value}
        {:tan, challenge, _session} -> {:error, {:tan_required, challenge_payload(challenge)}}
        {:vop, challenge, _session} -> {:error, {:vop, challenge}}
        error -> error
      end
    end
  end

  @doc """
  Downloads new statement PDFs for `account`.

  Uses `FinTS.Statements` (`HKKAU`/`HKEKA` or `HKEKP`) with the stored connection state.
  `opts[:known]` is a list of `{year, number}` pairs already stored;
  `opts[:on_challenge]` answers PIN/TAN requests.
  """
  @spec fetch_statements(Scope.t(), Account.t(), keyword()) ::
          {:ok, [Statements.statement()]} | {:error, term()}
  def fetch_statements(%Scope{} = scope, %Account{} = account, opts \\ []) do
    with :ok <- ensure_product_id(),
         {:ok, connection} <- account_connection(account),
         :ok <- ensure_owner(scope, connection),
         {:ok, profile} <- connection_profile(connection),
         key = pin_key(scope, profile),
         {:ok, state} <- connection_state(connection),
         {:ok, pin} <- pin(key, state, opts) do
      result = run_statements(connection, state, account, pin, opts)
      finish(result, key, pin)
    end
  end

  defp run_statements(connection, state, account, pin, opts) do
    with {:ok, session} <- open_session(connection, state, pin, opts) do
      case Statements.fetch(session, account_ref(account), library_opts(opts)) do
        {:ok, statements, session} ->
          _ = close(session)
          {:ok, statements}

        {:tan, challenge, session} ->
          _ = close(session)
          {:error, {:tan_required, challenge_payload(challenge)}}

        error ->
          error
      end
    end
  end

  @doc """
  Syncs the securities accounts of a native FinTS connection (`HKWPD`).

  The bank must enable the job in `HIPINS` and expose a depot account in the
  UPD; otherwise `FinTS.Depots.fetch/2` returns `:not_supported` or
  `:no_depots`. `opts[:on_challenge]` answers PIN/TAN requests.
  """
  @spec sync_depots(Scope.t(), String.t(), keyword()) ::
          {:ok, %{depots: non_neg_integer(), positions: non_neg_integer()}}
          | {:error, term()}
  def sync_depots(%Scope{} = scope, profile, opts \\ []) when is_binary(profile) do
    key = pin_key(scope, profile)

    with :ok <- ensure_product_id(),
         {:ok, connection, state} <- load_connection(scope, profile),
         {:ok, pin} <- pin(key, state, opts) do
      result = run_depots(scope, connection, state, pin, opts)
      finish(result, key, pin)
    end
  end

  defp run_depots(scope, connection, state, pin, opts) do
    with {:ok, session} <- open_session(connection, state, pin, opts) do
      result = Depots.fetch(session, library_opts(on_challenge: opts[:on_challenge]))
      _ = close(session)

      case result do
        {:ok, depots, _session} ->
          depots = Enum.map(depots, &depot_payload(&1, connection))

          Finance.Depots.import_fints(scope, depots,
            depot_prefix: connection.aspsp_name || profile(connection) || "FinTS",
            bank: connection.aspsp_name || profile(connection) || "FinTS"
          )

        {:tan, challenge, _session} ->
          {:error, {:tan_required, challenge_payload(challenge)}}

        error ->
          error
      end
    end
  end

  defp depot_payload(depot, connection) do
    %{
      external_id: "fints:#{connection.id}:#{depot.external_id}",
      display_id: depot.display_id,
      positions: depot.positions
    }
  end

  defp account_ref(%Account{} = account) do
    iban = blank(account.iban)
    number = blank(account.external_id)

    %{iban: iban, number: if(number == iban, do: nil, else: number)}
  end

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(value), do: value

  defp account_connection(%Account{bank_connection: %BankConnection{} = connection}),
    do: {:ok, connection}

  defp account_connection(%Account{bank_connection_id: nil}), do: {:error, :offline}

  defp account_connection(%Account{bank_connection_id: id}) do
    case Repo.get(BankConnection, id) do
      nil -> {:error, :offline}
      connection -> {:ok, connection}
    end
  end

  # The account's own connection must belong to the caller, and its state row
  # is used directly; looking it up by profile name could pick the state of a
  # different connection that shares the name.
  defp ensure_owner(%Scope{user: %{id: user_id}}, %BankConnection{user_id: user_id}), do: :ok
  defp ensure_owner(_scope, _connection), do: {:error, :offline}

  defp connection_state(%BankConnection{id: id}) do
    case Repo.get_by(FinTSState, bank_connection_id: id) do
      nil -> {:error, :missing_state}
      state -> {:ok, state}
    end
  end

  defp connection_profile(connection) do
    case profile(connection) do
      profile when is_binary(profile) and profile != "" -> {:ok, profile}
      _other -> {:error, :missing_profile}
    end
  end

  defp run_transfer(connection, state, pin, params, opts) do
    with {:ok, session} <- open_session(connection, state, pin, opts) do
      result = FinTS.Transfers.execute(session, params, library_opts(opts))
      _ = close(session)

      case result do
        {:ok, result, _session} -> {:ok, result}
        {:tan, challenge, _session} -> {:error, {:challenge, challenge_payload(challenge)}}
        {:vop, challenge, _session} -> {:error, {:vop, challenge}}
        error -> error
      end
    end
  end

  ## Setup

  defp run_setup(scope, params, pin, opts) do
    connection = %BankConnection{
      institution_id: params.bank_code,
      aspsp_name: params[:bank_name] || params.profile,
      metadata: %{}
    }

    state = %FinTSState{
      system_id: "0",
      user_id: params.login,
      customer_id: params[:customer] || params.login,
      endpoint: params.server,
      product_name: params[:product_id] || product_name(),
      product_version: params[:product_version] || "1.0",
      tan_method: normalize_tan_method(params[:tan_mode])
    }

    from = Date.add(Date.utc_today(), -(params[:days] || 90))
    to = Date.utc_today()

    with {:ok, sync_session} <- synchronize(connection, state, pin, opts),
         :ok <- close(sync_session),
         state = %{
           state
           | system_id: sync_session.system_id,
             bpd_version: sync_session.params.bpd_version,
             upd_version: sync_session.params.upd_version,
             tan_method: choose_tan(sync_session, state.tan_method),
             bpd: Map.drop(Map.from_struct(sync_session.params), [:accounts]),
             upd: %{upd_version: sync_session.params.upd_version, accounts: []}
         },
         {:ok, session} <- open_session(connection, state, pin, opts),
         {:ok, results, session} <- fetch(session, from, to, opts),
         :ok <- close(session),
         {:ok, summary} <-
           import_payload(scope, connection, session.params, results, from, to, params.profile),
         :ok <- store_state(summary.connection_id, state, session),
         :ok <- mark_profile(summary.connection_id, params.profile) do
      {:ok, summary}
    end
  end

  # Without a configured TAN method the synchronisation runs one-step (999);
  # the bank then names the allowed methods (3920) and the dialog picks one.
  defp synchronize(connection, state, pin, opts) do
    connection
    |> dialog_open_opts(state, pin, opts)
    |> Keyword.merge(synchronize: true, security_function: state.tan_method || "999")
    |> Dialog.open()
    |> answer_challenge(opts)
  end

  defp validate_setup(params) do
    required = [:profile, :bank_code, :login, :server]

    case Enum.find(required, &(is_nil(params[&1]) or params[&1] == "")) do
      nil -> {:ok, params}
      missing -> {:error, {:missing_param, missing}}
    end
  end

  defp setup_pin(params, opts) do
    case params[:pin] do
      pin when is_binary(pin) and pin != "" -> {:ok, pin}
      _other -> request_secret(password_challenge(params.login), opts)
    end
  end

  defp normalize_tan_method(nil), do: nil

  defp normalize_tan_method(value) do
    value = to_string(value)
    if byte_size(value) > 3, do: String.slice(value, -3, 3), else: value
  end

  ## Sync

  defp run_sync(scope, connection, state, pin, opts) do
    from = from_date(connection, opts)
    to = Date.utc_today()

    with {:ok, session} <- open_session(connection, state, pin, opts),
         {:ok, results, session} <- fetch(session, from, to, opts),
         {standing_orders, session} = fetch_standing_orders(session, opts),
         :ok <- close(session),
         {:ok, summary} <-
           import_payload(
             scope,
             connection,
             session.params,
             results,
             from,
             to,
             profile(connection)
           ),
         :ok <- store_state(summary.connection_id, state, session),
         :ok <- mark_profile(summary.connection_id, profile(connection)) do
      import_standing_orders(scope, summary.connection_id, standing_orders)
      {:ok, summary}
    end
  end

  # Standing orders are optional: a bank without HKCDB, a TAN request or a
  # rejection must not fail the transaction sync, so errors only skip them.
  defp fetch_standing_orders(session, opts) do
    sync_opts = library_opts(on_challenge: opts[:on_challenge], bics: opts[:bics])

    case FinTS.StandingOrders.fetch(session, sync_opts) do
      {:ok, orders, session} ->
        {orders, session}

      {:error, :not_supported} ->
        {nil, session}

      {:tan, _challenge, session} ->
        Logger.info("FinTS standing orders skipped: TAN required")
        {nil, session}

      {:error, reason} ->
        Logger.warning("FinTS standing orders skipped: #{inspect(reason)}")
        {nil, session}
    end
  end

  defp import_standing_orders(_scope, _connection_id, nil), do: :ok

  defp import_standing_orders(scope, connection_id, orders_by_iban) do
    accounts =
      Repo.all(
        from account in Account,
          where:
            account.user_id == ^scope.user.id and account.bank_connection_id == ^connection_id
      )

    Enum.each(orders_by_iban, fn {iban, orders} ->
      case Enum.find(accounts, &(normalize_iban(&1.iban) == normalize_iban(iban))) do
        nil -> :ok
        account -> Finance.StandingOrders.import_bank(scope, account, orders)
      end
    end)
  end

  defp normalize_iban(nil), do: nil
  defp normalize_iban(iban), do: iban |> String.replace(" ", "") |> String.upcase()

  defp open_session(connection, state, pin, opts) do
    Dialog.open(dialog_open_opts(connection, state, pin, opts))
    |> answer_challenge(opts)
  end

  defp fetch(session, from, to, opts) do
    sync_opts = library_opts(from: from, to: to, on_challenge: opts[:on_challenge])
    sync_opts = if opts[:bics], do: Keyword.put(sync_opts, :bics, opts[:bics]), else: sync_opts

    case Sync.fetch(session, sync_opts) do
      {:ok, results, session} -> {:ok, results, session}
      {:tan, challenge, _session} -> {:error, {:tan_required, challenge_payload(challenge)}}
      error -> error
    end
  end

  defp close(session) do
    _ = Dialog.close(session)
    :ok
  end

  defp from_date(connection, opts) do
    case history_days(opts[:history]) do
      nil -> incremental_from(connection)
      days -> Date.add(Date.utc_today(), -days)
    end
  end

  defp incremental_from(%BankConnection{last_synced_at: nil}),
    do: Date.add(Date.utc_today(), -90)

  defp incremental_from(%BankConnection{last_synced_at: %DateTime{} = synced}) do
    synced |> DateTime.add(-7, :day) |> DateTime.to_date()
  end

  defp incremental_from(%BankConnection{last_synced_at: %NaiveDateTime{} = synced}) do
    synced |> NaiveDateTime.add(-7, :day) |> NaiveDateTime.to_date()
  end

  defp history_days(nil), do: nil
  defp history_days(false), do: nil
  defp history_days(true), do: @history_days

  defp history_days(days) when is_integer(days) and days > 0 do
    min(days, @history_days)
  end

  defp history_days(_other), do: nil

  ## Payload

  defp import_payload(scope, connection, params, results, from, to, profile) do
    payload = %{
      "bank_name" => connection.aspsp_name || params.bank_name || profile,
      "blz" => blz(params, connection),
      "fetched_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "from" => Date.to_iso8601(from),
      "to" => Date.to_iso8601(to),
      "accounts" => Enum.map(results, &account_payload/1)
    }

    LedgerImport.import_payload(scope, payload,
      provider: "fints",
      source: "fints_elixir",
      profile: profile
    )
  end

  defp account_payload(%{account: account, balance: balance, transactions: transactions}) do
    %{
      "kind" => "sepa",
      "iban" => account.iban,
      "currency" => account.currency || "EUR",
      "type_label" => account.product || "Bankkonto",
      "owner" => account.owner_1,
      "balance" => balance_payload(balance),
      "transactions" => Enum.map(transactions, &transaction_payload/1),
      "pending_complete" => true
    }
  end

  # `LedgerImport` takes the payload with string keys and text values.
  defp balance_payload(nil), do: nil

  defp balance_payload(%FinTS.Balance{} = balance) do
    %{
      "amount" => Decimal.to_string(balance.amount, :normal),
      "currency" => balance.currency,
      "date" => balance.date && Date.to_iso8601(balance.date)
    }
  end

  defp transaction_payload(%FinTS.Transaction{} = transaction) do
    %{
      "external_id" => transaction.external_id,
      "booking_date" => Date.to_iso8601(transaction.booking_date),
      "value_date" => transaction.value_date && Date.to_iso8601(transaction.value_date),
      "amount" => Decimal.to_string(transaction.amount, :normal),
      "currency" => transaction.currency,
      "payee" => transaction.payee,
      "payer" => transaction.payer,
      "iban" => transaction.iban,
      "purpose" => transaction.purpose,
      "transaction_type" => transaction.transaction_type,
      "end_to_end_reference" => transaction.end_to_end_reference,
      "customer_reference" => transaction.customer_reference,
      "status" => if(transaction.status == :pending, do: "PDNG", else: "BOOK"),
      "raw" => transaction.raw
    }
  end

  defp blz(params, connection) do
    bank_identifier = params.bank_identifier
    get_map(bank_identifier, :bank_code) || connection.institution_id
  end

  ## State

  defp store_state(connection_id, state, session) do
    params = session.params
    current = Repo.get_by(FinTSState, bank_connection_id: connection_id) || %FinTSState{}

    attrs = %{
      bank_connection_id: connection_id,
      system_id: session.system_id,
      user_id: state.user_id,
      customer_id: state.customer_id,
      endpoint: state.endpoint,
      product_name: state.product_name,
      product_version: state.product_version,
      bpd: Map.drop(Map.from_struct(params), [:accounts]),
      upd: %{upd_version: params.upd_version, accounts: params.accounts},
      bpd_version: params.bpd_version,
      upd_version: params.upd_version,
      tan_method: session.security_function || choose_tan(params, state.tan_method)
    }

    case current |> FinTSState.changeset(attrs) |> Repo.insert_or_update() do
      {:ok, _state} -> :ok
      {:error, changeset} -> {:error, {:state, changeset}}
    end
  end

  defp mark_profile(connection_id, profile) do
    connection = Repo.get!(BankConnection, connection_id)

    metadata =
      Map.merge(connection.metadata || %{}, %{
        "profile" => profile,
        "source" => "fints_elixir"
      })

    case connection |> Ecto.Changeset.change(metadata: metadata) |> Repo.update() do
      {:ok, _connection} -> :ok
      {:error, changeset} -> {:error, {:connection, changeset}}
    end
  end

  # An explicit method wins, then the one the dialog picked from the allowed
  # methods (3920), then an app (decoupled) method of the BPD.
  defp choose_tan(session, explicit) do
    methods = session.params.tan_methods
    codes = Enum.map(methods, &get_map(&1, :code))
    decoupled = Enum.find(methods, &get_map(&1, :decoupled))

    cond do
      explicit && explicit in codes -> explicit
      session.security_function in codes -> session.security_function
      decoupled -> get_map(decoupled, :code)
      "901" in codes -> "901"
      true -> List.first(codes) || explicit || "901"
    end
  end

  ## Connection lookup

  defp load_connection(scope, profile) do
    case Enum.find(connections(scope), &(profile(&1) == profile)) do
      nil ->
        {:error, :unknown_profile}

      connection ->
        with {:ok, state} <- connection_state(connection) do
          {:ok, connection, state}
        end
    end
  end

  defp connections(scope) do
    Repo.all(from connection in BankConnection, where: connection.user_id == ^scope.user.id)
  end

  defp profile(connection), do: (connection.metadata || %{})["profile"]

  ## PIN/TAN

  defp pin(key, state, opts) do
    case PinCache.fetch(key) do
      pin when is_binary(pin) -> {:ok, pin}
      nil -> request_secret(password_challenge(state.user_id), opts)
    end
  end

  # `username` is the FinTS login. The PIN dialog puts it into a hidden
  # username field, so password managers can fill the PIN of the right bank.
  defp password_challenge(login) do
    %{
      "type" => "password",
      "title" => "FinTS",
      "text" => "Bitte die PIN eingeben.",
      "username" => login
    }
  end

  defp request_secret(challenge, opts) do
    case opts[:on_challenge] do
      fun when is_function(fun, 1) ->
        case fun.(challenge) do
          {:ok, secret} when is_binary(secret) -> {:ok, secret}
          secret when is_binary(secret) -> {:ok, secret}
          {:error, reason} -> {:error, {:challenge_failed, reason}}
          other -> {:error, {:invalid_challenge_response, other}}
        end

      _other ->
        {:error, :pin_required}
    end
  end

  defp answer_challenge({:ok, session}, _opts), do: {:ok, session}

  defp answer_challenge({:tan, challenge, session}, opts) do
    with {:ok, secret} <- request_secret(challenge_payload(challenge), opts) do
      case Dialog.submit_tan(session, challenge, secret) do
        {:ok, _segments, session} -> {:ok, session}
        {:tan, challenge, _session} -> {:error, {:tan_required, challenge_payload(challenge)}}
        error -> error
      end
    end
  end

  defp answer_challenge(error, _opts), do: error

  # The library hands out `FinTS.Challenge` structs; the LiveViews and the
  # callers of this module share a string-keyed challenge map with the other
  # bank connectors. `on_challenge` callbacks therefore get the map.
  defp library_opts(opts) do
    case opts[:on_challenge] do
      fun when is_function(fun, 1) ->
        Keyword.put(opts, :on_challenge, fn challenge -> fun.(challenge_payload(challenge)) end)

      _other ->
        opts
    end
  end

  defp challenge_payload(%FinTS.Challenge{} = challenge) do
    %{
      "type" => "tan",
      "method" => challenge.method,
      "method_name" => challenge.method_name,
      "text" => challenge.text,
      "image_base64" => challenge.image && Base.encode64(challenge.image),
      "mime_type" => challenge.image_type,
      "decoupled" => challenge.decoupled,
      "zka_tan_name" => if(challenge.decoupled, do: "Decoupled"),
      "task_reference" => challenge.task_reference,
      "process" => challenge.process
    }
  end

  defp finish({:ok, _summary} = result, key, pin) do
    PinCache.put(key, pin)
    result
  end

  # Only a bank rejection may mean a wrong PIN; resending a wrong PIN risks a
  # lock, so it is forgotten. Cancelled or timed-out TAN approvals, network
  # and import errors keep the PIN cached.
  defp finish({:error, {:bank, _errors}} = error, key, _pin) do
    PinCache.delete(key)
    error
  end

  defp finish(error, _key, _pin), do: error

  # The product id registered at fints.org identifies this software to the
  # bank. It is required; an unregistered fallback would be rejected by some
  # banks or silently sent in the bank's logs.
  defp product_name do
    case Application.get_env(:finance, :fints, [])[:product_id] ||
           System.get_env("FINTS_PRODUCT_ID") do
      id when is_binary(id) and id != "" -> id
      _missing -> nil
    end
  end

  defp ensure_product_id(override \\ nil)

  defp ensure_product_id(override) when is_binary(override) and override != "", do: :ok

  defp ensure_product_id(_override) do
    if product_name(), do: :ok, else: {:error, :missing_product_id}
  end

  defp dialog_open_opts(connection, state, pin, opts) do
    [
      endpoint: state.endpoint,
      bank: bank(connection),
      user_id: state.user_id,
      customer_id: state.customer_id,
      pin: pin,
      system_id: state.system_id || "0",
      bpd_version: state.bpd_version || 0,
      upd_version: state.upd_version || 0,
      product_name: product_name() || state.product_name,
      product_version: state.product_version || "1.0",
      security_function: state.tan_method || "901",
      params: params_from_state(state),
      transport: opts[:transport] || FinTS.Transport.impl(),
      timeout: opts[:timeout] || 30_000
    ]
  end

  defp bank(%BankConnection{institution_id: bank_code}) do
    %{country: "280", bank_code: bank_code}
  end

  defp params_from_state(state) do
    bpd = state.bpd || %{}
    upd = state.upd || %{}

    %Params{
      bpd_version: state.bpd_version,
      bank_identifier: get_map(bpd, :bank_identifier),
      bank_name: get_map(bpd, :bank_name),
      max_message_length: get_map(bpd, :max_message_length),
      communication_address: get_map(bpd, :communication_address),
      tan_methods: get_map(bpd, :tan_methods) || [],
      tan_version: get_map(bpd, :tan_version) || 0,
      vop: get_map(bpd, :vop),
      camt_formats: get_map(bpd, :camt_formats) || [],
      sepa_formats: get_map(bpd, :sepa_formats) || [],
      instant_formats: get_map(bpd, :instant_formats) || [],
      instant_purpose_codes: get_map(bpd, :instant_purpose_codes) || [],
      pin_tan: get_map(bpd, :pin_tan),
      jobs: get_map(bpd, :jobs) || %{},
      parameter_versions: get_map(bpd, :parameter_versions) || %{},
      upd_version: state.upd_version,
      upd_usage: get_map(upd, :upd_usage),
      user_identifier: get_map(upd, :user_identifier),
      accounts: []
    }
  end

  defp get_map(nil, _key), do: nil

  defp get_map(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp get_map(_other, _key), do: nil
end
