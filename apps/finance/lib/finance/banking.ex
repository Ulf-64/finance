defmodule Finance.Banking do
  @moduledoc """
  PSD2 bank connections: start the bank authorization, store the resulting
  session, and map the provider's accounts onto local `Finance.Account` rows.

  Transaction synchronization is handled by `Finance.Banking.Sync` (see the
  worker) and deliberately kept out of this context.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Banking.BankConnection
  alias Finance.Banking.HanseaticSource
  alias Finance.Banking.FinTSClient
  alias Finance.Banking.LedgerImport
  alias Finance.Banking.Source
  alias Finance.Banking.StrikeClient
  alias Finance.Repo

  @doc "Lists the user's connections, newest first, with their accounts."
  def list_connections(%Scope{} = scope) do
    BankConnection
    |> where(user_id: ^scope.user.id)
    |> order_by(desc: :inserted_at)
    |> preload(:accounts)
    |> Repo.all()
  end

  @doc "PubSub topic for a user's banking updates."
  def topic(user_id), do: "banking:#{user_id}"

  def subscribe(%Scope{} = scope) do
    Phoenix.PubSub.subscribe(Finance.PubSub, topic(scope.user.id))
  end

  def broadcast(user_id, message) do
    Phoenix.PubSub.broadcast(Finance.PubSub, topic(user_id), message)
  end

  @doc "URL the bank/provider redirects back to. Must be registered with the provider."
  def callback_url do
    Application.get_env(:finance, :enable_banking, [])[:redirect_url] ||
      "http://localhost:4000/banking/callback"
  end

  @doc """
  Whether the PSD2 integration (Enable Banking) is offered.

  Off by default; set `PSD2_ENABLED=true` to re-enable the wizard option,
  scheduled PSD2 syncs and PSD2 payments.
  """
  def psd2_enabled?, do: Application.get_env(:finance, :psd2_enabled, false)

  @doc """
  Returns `true` when a consent is expired or expires within seven days.
  `nil` (FinTS connections, never-expiring consents) is false.
  """
  def consent_expiring?(%BankConnection{consent_valid_until: nil}), do: false

  def consent_expiring?(%BankConnection{consent_valid_until: %DateTime{} = valid_until}) do
    DateTime.compare(valid_until, DateTime.add(DateTime.utc_now(), 7, :day)) in [:lt, :eq]
  end

  def get_connection!(%Scope{} = scope, id) do
    Repo.get_by!(BankConnection, id: id, user_id: scope.user.id)
  end

  @doc "Returns the available banks for `country` from the configured provider."
  def list_aspsps(country \\ "DE") do
    if psd2_enabled?(), do: Source.impl().list_aspsps(country), else: {:error, :psd2_disabled}
  end

  @doc """
  Creates a pending connection and asks the provider for the bank's
  authorization URL. The row exists before the redirect so the callback can
  verify `state` against the database.

  Options:

    * `:metadata` — extra connection metadata. The setup wizard stores
      `%{"return_to" => "accounts_connect"}` so the callback returns to the
      wizard instead of the account list.
  """
  def start_auth(%Scope{} = scope, aspsp, redirect_url, opts \\ []) do
    if psd2_enabled?(),
      do: do_start_auth(scope, aspsp, redirect_url, opts),
      else: {:error, :psd2_disabled}
  end

  defp do_start_auth(%Scope{} = scope, aspsp, redirect_url, opts) do
    state = random_state()

    attrs = %{
      provider: Source.impl().provider(),
      institution_id: field(aspsp, "id") || field(aspsp, "name"),
      aspsp_name: field(aspsp, "name"),
      aspsp_country: field(aspsp, "country") || "DE",
      state: state,
      metadata: Keyword.get(opts, :metadata, %{})
    }

    if active_connection?(scope, attrs.aspsp_name) do
      {:error, :already_connected}
    else
      with {:ok, connection} <-
             %BankConnection{user_id: scope.user.id}
             |> BankConnection.changeset(attrs)
             |> Repo.insert(),
           {:ok, %{url: url}} <- Source.impl().start_auth(aspsp, redirect_url, state) do
        {:ok, %{connection: connection, url: url}}
      else
        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset}

        {:error, reason} ->
          # A failed provider call must not leave an orphaned pending row.
          discard_pending(scope, state)
          {:error, reason}
      end
    end
  end

  @doc """
  Starts a fresh authorization for an existing connection (expired, denied or
  revoked). Reuses the connection row so the provider's accounts keep their
  `external_id` mapping and local history.
  """
  def reconnect(%Scope{} = scope, %BankConnection{} = connection, redirect_url \\ nil) do
    if psd2_enabled?(),
      do: do_reconnect(scope, connection, redirect_url),
      else: {:error, :psd2_disabled}
  end

  defp do_reconnect(%Scope{} = scope, %BankConnection{} = connection, redirect_url) do
    connection = Repo.get_by!(BankConnection, id: connection.id, user_id: scope.user.id)
    state = random_state()
    aspsp = %{"name" => connection.aspsp_name, "country" => connection.aspsp_country}
    redirect_url = redirect_url || callback_url()

    with {:ok, connection} <-
           connection
           |> BankConnection.complete_changeset(%{
             status: "pending",
             state: state,
             provider_session_id: nil,
             last_consent_reminder_at: nil,
             last_error: nil
           })
           |> Repo.update(),
         {:ok, %{url: url}} <- Source.impl().start_auth(aspsp, redirect_url, state) do
      {:ok, %{connection: connection, url: url}}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset}

      {:error, reason} ->
        connection
        |> BankConnection.complete_changeset(%{
          status: "expired",
          last_error: inspect(reason)
        })
        |> Repo.update()

        {:error, reason}
    end
  end

  @doc """
  Marks a pending connection as denied when the provider redirects back with an
  error instead of a code.
  """
  def fail_auth(_scope, nil, _reason), do: {:error, :unknown_state}
  def fail_auth(_scope, "", _reason), do: {:error, :unknown_state}

  def fail_auth(%Scope{} = scope, state, reason) do
    case Repo.get_by(BankConnection, user_id: scope.user.id, state: state, status: "pending") do
      nil ->
        {:error, :unknown_state}

      connection ->
        connection
        |> BankConnection.complete_changeset(%{
          status: "denied",
          last_error: if(is_binary(reason), do: reason, else: inspect(reason)),
          state: nil
        })
        |> Repo.update()
    end
  end

  @doc "Enqueues an immediate sync for one connection."
  def request_sync(%Scope{} = scope, %BankConnection{} = connection) do
    connection = Repo.get_by!(BankConnection, id: connection.id, user_id: scope.user.id)

    %{connection_id: connection.id}
    |> Finance.Banking.SyncWorker.new(unique: false)
    |> Oban.insert()
  end

  @doc """
  Enqueues an immediate sync for each of the user's active PSD2 connections
  and returns how many were enqueued. FinTS and the web-login providers need
  a PIN or TAN and keep their interactive flows on /accounts.
  """
  def request_sync_all(%Scope{} = scope) do
    if psd2_enabled?() do
      provider = Source.impl().provider()

      BankConnection
      |> where(user_id: ^scope.user.id, status: "active", provider: ^provider)
      |> select([c], c.id)
      |> Repo.all()
      |> Enum.map(&Finance.Banking.SyncWorker.new(%{connection_id: &1}, unique: false))
      |> Oban.insert_all()
      |> length()
    else
      0
    end
  end

  @doc """
  Returns the user's connections with a sync job that is queued or running,
  as a map of connection id to the time the job started (`nil` while
  queued), so a page opened mid-sync can show it.
  """
  def syncing_connections(%Scope{} = scope) do
    connection_ids =
      BankConnection
      |> where(user_id: ^scope.user.id)
      |> select([c], c.id)
      |> Repo.all()
      |> MapSet.new()

    Oban.Job
    |> where(worker: "Finance.Banking.SyncWorker")
    |> where([j], j.state in ["available", "executing"])
    |> select([j], {j.args, j.attempted_at})
    |> Repo.all()
    |> Enum.map(fn {args, attempted_at} -> {args["connection_id"], attempted_at} end)
    |> Enum.filter(fn {id, _} -> MapSet.member?(connection_ids, id) end)
    |> Map.new()
  end

  @doc """
  Phase 1 of the Hanseatic Bank sync: login id + password start the web login.
  If the bank requests a strong customer authentication, the returned session
  carries the SCA type (`"app"`, `"sms"` or `"email"`) for `hanseatic_sync/3`.
  """
  def hanseatic_login(login_id, password) do
    HanseaticSource.impl().login(login_id, password)
  end

  @doc """
  Phase 2: complete the SCA (Secure App approval or one-time code), read the
  accounts and bookings, and write them through `Finance.Banking.LedgerImport`.

  While a Secure App approval is still pending the source returns
  `{:error, {:approval_pending, session}}`; the caller keeps that session and
  retries.
  """
  def hanseatic_sync(%Scope{} = scope, session, code) do
    with {:ok, %{ledger: ledger}} <- HanseaticSource.impl().fetch(session, code, :accounts) do
      LedgerImport.import_payload(scope, ledger,
        provider: "hanseatic",
        source: "hanseatic_web",
        institution_id: "20120700"
      )
    end
  end

  @doc "Whether a Strike API key is configured on the server."
  def strike_configured?, do: StrikeClient.configured?()

  @doc """
  Reads the Strike balances and writes one account per currency through
  `Finance.Banking.LedgerImport`. The BTC balance is booked as its EUR value
  at the current Strike rate. Currencies with a zero balance are skipped
  unless their account already exists, so a drained balance still updates.
  """
  def strike_sync(%Scope{} = scope) do
    with {:ok, balances} when is_list(balances) <- StrikeClient.balances(),
         {:ok, btc_eur} <- strike_btc_eur(balances) do
      existing = strike_account_ids(scope)

      accounts =
        for %{"currency" => currency, "total" => total} <- balances,
            amount = Decimal.new(total),
            not Decimal.eq?(amount, 0) or currency in existing do
          strike_account(currency, amount, btc_eur)
        end

      LedgerImport.import_payload(
        scope,
        %{
          "bank_name" => "Strike.me",
          "fetched_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "accounts" => accounts
        },
        provider: "strike",
        source: "strike_api"
      )
    end
  end

  # The ticker is only needed when there is a BTC balance to convert.
  defp strike_btc_eur(balances) do
    if Enum.any?(balances, &(&1["currency"] == "BTC")) do
      with {:ok, rates} when is_list(rates) <- StrikeClient.ticker() do
        case Enum.find(rates, &(&1["sourceCurrency"] == "BTC" and &1["targetCurrency"] == "EUR")) do
          %{"amount" => rate} -> {:ok, Decimal.new(rate)}
          nil -> {:error, {:strike, :no_rate}}
        end
      end
    else
      {:ok, nil}
    end
  end

  defp strike_account_ids(scope) do
    Account
    |> join(:inner, [a], c in BankConnection, on: c.id == a.bank_connection_id)
    |> where([a, c], a.user_id == ^scope.user.id and c.provider == "strike")
    |> select([a], a.external_id)
    |> Repo.all()
  end

  defp strike_account("BTC", amount, btc_eur) do
    %{
      "accountnumber" => "BTC",
      "currency" => "EUR",
      "type_label" => "Wallet",
      "balance" => %{
        "amount" => amount |> Decimal.mult(btc_eur) |> Decimal.round(2) |> Decimal.to_string(),
        "currency" => "EUR"
      },
      "transactions" => []
    }
  end

  defp strike_account(currency, amount, _btc_eur) do
    %{
      "accountnumber" => currency,
      "currency" => currency,
      "type_label" => "Wallet",
      "balance" => %{"amount" => Decimal.to_string(amount), "currency" => currency},
      "transactions" => []
    }
  end

  @doc """
  Syncs an existing native FinTS profile.

  The setup wizard uses this for existing native profiles. `opts` are passed
  to the client; `:on_challenge` answers PIN/TAN requests.
  """
  def sync_fints(%Scope{} = scope, profile, opts \\ []) when is_binary(profile) do
    FinTSClient.sync(scope, profile, opts)
  end

  @doc "Whether the PIN of FinTS `profile` is cached (see `Finance.Banking.PinCache`)."
  def fints_pin_cached?(%Scope{} = scope, profile), do: FinTSClient.pin_cached?(scope, profile)

  @doc "Forgets the cached PIN of FinTS `profile`."
  def forget_fints_pin(%Scope{} = scope, profile), do: FinTSClient.forget_pin(scope, profile)

  @doc """
  Sends one native FinTS transfer.

  `params` uses atom keys such as `:account_iban`, `:creditor_iban`,
  `:creditor_name`, `:amount` and `:remittance`; `:instant` selects HKIPZ.
  """
  def transfer_fints(%Scope{} = scope, profile, params, opts \\ []) do
    FinTSClient.transfer(scope, profile, params, opts)
  end

  @doc "Deletes one scheduled FinTS transfer, see `FinTSClient.delete_scheduled_transfer/5`."
  def delete_scheduled_fints(%Scope{} = scope, profile, account_iban, select, opts \\ []) do
    FinTSClient.delete_scheduled_transfer(scope, profile, account_iban, select, opts)
  end

  @doc "Changes one scheduled FinTS transfer, see `FinTSClient.change_scheduled_transfer/6`."
  def change_scheduled_fints(%Scope{} = scope, profile, account_iban, select, changes, opts \\ []) do
    FinTSClient.change_scheduled_transfer(scope, profile, account_iban, select, changes, opts)
  end

  @doc """
  Creates a new native FinTS profile and imports its accounts.

  Parameters and options are documented in `Finance.Banking.FinTSClient.setup_profile/3`.
  """
  def setup_fints_profile(%Scope{} = scope, params, opts \\ []) do
    FinTSClient.setup_profile(scope, params, opts)
  end

  @doc """
  Completes the redirect: exchanges `code` for a provider session, marks the
  connection active, and creates/updates the accounts the customer approved.
  """
  def complete_auth(scope, state, code, opts \\ [])

  def complete_auth(_scope, nil, _code, _opts), do: {:error, :unknown_state}
  def complete_auth(_scope, "", _code, _opts), do: {:error, :unknown_state}

  def complete_auth(%Scope{} = scope, state, code, opts) do
    with {:ok, connection} <- pending_connection(scope, state),
         {:ok, session} <- Source.impl().complete_auth(code) do
      persist_session(scope, connection, session, opts)
    end
  end

  defp pending_connection(scope, state) do
    case Repo.get_by(BankConnection, user_id: scope.user.id, state: state, status: "pending") do
      nil -> {:error, :unknown_state}
      connection -> {:ok, connection}
    end
  end

  defp persist_session(scope, connection, session, opts) do
    Repo.transaction(fn ->
      {:ok, connection} =
        connection
        |> BankConnection.complete_changeset(%{
          provider_session_id: session.session_id,
          status: "active",
          consent_valid_until: session.valid_until,
          last_consent_reminder_at: nil,
          last_error: nil,
          state: nil
        })
        |> Repo.update()

      accounts = Enum.map(session.accounts, &upsert_provider_account!(scope, connection, &1))

      {Repo.preload(connection, :accounts), accounts}
    end)
    |> case do
      {:ok, {connection, _accounts}} ->
        if Keyword.get(opts, :enqueue, true), do: enqueue_sync(connection)
        {:ok, connection}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Revokes the provider session and marks the connection as revoked. Local
  accounts and transactions stay in place — disconnecting a bank must never
  delete financial history.
  """
  def disconnect(%Scope{} = scope, %BankConnection{} = connection) do
    connection = Repo.get_by!(BankConnection, id: connection.id, user_id: scope.user.id)

    if connection.provider_session_id do
      # Best effort: the local revocation must succeed even when the provider
      # is unreachable. The session expires on its own at worst.
      _ = Source.impl().delete_session(connection.provider_session_id)
    end

    connection
    |> BankConnection.complete_changeset(%{
      provider_session_id: nil,
      status: "revoked",
      last_consent_reminder_at: nil,
      last_error: nil,
      state: nil
    })
    |> Repo.update()
  end

  @doc """
  Deletes a connection the user no longer needs: only one that is not active
  and holds no accounts, e.g. a leftover of a failed authorization. Anything
  else must be disconnected (`disconnect/2`) so history stays in place.
  """
  def remove_connection(%Scope{} = scope, %BankConnection{} = connection) do
    connection =
      BankConnection
      |> Repo.get_by!(id: connection.id, user_id: scope.user.id)
      |> Repo.preload(:accounts)

    cond do
      connection.status == "active" -> {:error, :active}
      connection.accounts != [] -> {:error, :has_accounts}
      true -> delete_connection(connection)
    end
  end

  @doc """
  Removes a connection row, revoking its provider session first when one is
  still present (best effort).

  Used by context-level cleanup — e.g. when the last account of a connection
  is deleted, the connection has nothing left to manage. The explicit UI
  action is `disconnect/2`, which keeps the row as history.
  """
  def delete_connection(%BankConnection{} = connection) do
    if connection.provider_session_id do
      _ = Source.impl().delete_session(connection.provider_session_id)
    end

    Repo.delete(connection)
  end

  ## Helpers

  defp enqueue_sync(connection) do
    %{connection_id: connection.id}
    |> Finance.Banking.SyncWorker.new()
    |> Oban.insert()

    :ok
  end

  defp upsert_provider_account!(scope, connection, provider_account) do
    external_id = field(provider_account, "uid")
    iban = get_in(provider_account, ["account_id", "iban"])

    if is_nil(external_id) do
      raise ArgumentError, "provider account without uid: #{inspect(provider_account)}"
    end

    attrs = %{
      name: account_name(provider_account),
      iban: iban,
      bank: connection.aspsp_name,
      type: field(provider_account, "cash_account_type"),
      currency: field(provider_account, "currency") || "EUR",
      external_id: external_id
    }

    account =
      Repo.get_by(Account,
        user_id: scope.user.id,
        bank_connection_id: connection.id,
        external_id: external_id
      ) ||
        (iban && Repo.get_by(Account, user_id: scope.user.id, iban: iban)) ||
        %Account{user_id: scope.user.id, bank_connection_id: connection.id}

    # An existing account keeps the name the user knows it by.
    attrs = if account.id, do: Map.delete(attrs, :name), else: attrs

    # The IBAN fallback can belong to an earlier connection. Re-attach it to
    # the current one so a reconnect never duplicates the account.
    {:ok, account} =
      account
      |> Account.banking_changeset(attrs)
      |> Ecto.Changeset.put_change(:bank_connection_id, connection.id)
      |> Repo.insert_or_update()

    account
  end

  defp active_connection?(scope, aspsp_name) do
    Repo.exists?(
      from(c in BankConnection,
        where:
          c.user_id == ^scope.user.id and c.aspsp_name == ^aspsp_name and
            c.status == "active"
      )
    )
  end

  # Providers may send blank names (e.g. Wise currency balances), so blank
  # strings fall through to the next candidate.
  defp account_name(provider_account) do
    ["name", "product", "details"]
    |> Enum.map(&field(provider_account, &1))
    |> Enum.find(&(is_binary(&1) and String.trim(&1) != "")) ||
      fallback_account_name(
        get_in(provider_account, ["account_id", "iban"]),
        field(provider_account, "currency")
      )
  end

  defp fallback_account_name(nil, currency) when is_binary(currency) and currency != "",
    do: "Konto " <> currency

  defp fallback_account_name(nil, _currency), do: "Bankkonto"

  defp fallback_account_name(iban, _currency) when is_binary(iban) do
    "Konto " <> String.slice(iban, -4, 4)
  end

  defp discard_pending(scope, state) do
    from(c in BankConnection,
      where: c.user_id == ^scope.user.id and c.state == ^state and c.status == "pending"
    )
    |> Repo.delete_all()
  end

  defp random_state do
    :crypto.strong_rand_bytes(32)
    |> Base.url_encode64(padding: false)
  end

  defp field(map, key) when is_map(map), do: Map.get(map, key)
  defp field(_map, _key), do: nil
end
