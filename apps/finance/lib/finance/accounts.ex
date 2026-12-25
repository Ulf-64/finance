defmodule Finance.Accounts do
  @moduledoc """
  CRUD over the user's own bank accounts.

  Accounts are the user's own (single-user app — see `Finance.Account`
  schema). Each transaction can optionally belong to one account; the
  link is nullable so existing data isn't broken before the user
  backfills.
  """

  import Ecto.Query

  alias Finance.{Account, Repo, Transaction}
  alias Finance.Accounts.Scope
  alias Finance.Banking.BankConnection

  @doc """
  Returns all accounts, annotated with `:transaction_count` (all attached
  transactions), `:current_balance` and `:balances`.

  `:balances` holds one `{currency, balance}` per currency the account holds
  (SPECIFICATION.md §6.11.1): the account's own currency carries the Saldo
  anchor, foreign-currency bookings add a balance in their own currency.
  Nothing is converted. `:current_balance` is the balance in the account's own
  currency:

  `balance + Σ amount where booking_date > balance_date` (only bookings in
  the account currency). A booking dated *on* the cutoff counts as already
  reflected in the Saldo. When `balance_date` is `nil` the Saldo is treated as
  an opening balance and every booking counts. Ordered by manual `sort`, then
  name for stable UI display.
  """
  def list_accounts(%Scope{} = scope) do
    counts =
      from(t in Transaction,
        where: t.user_id == ^scope.user.id and t.splitted != 1 and not is_nil(t.account_id),
        group_by: t.account_id,
        select: {t.account_id, count(t.id)}
      )
      |> Repo.all()
      |> Map.new()

    sums =
      from(t in Transaction,
        join: a in Account,
        on: a.id == t.account_id,
        where: t.user_id == ^scope.user.id and t.splitted != 1,
        where: is_nil(a.balance_date) or t.booking_date > a.balance_date,
        group_by: [t.account_id, t.currency],
        # See Finance.Transactions.money_sum/1 — SQLite sums decimals as
        # doubles, so the rounding has to happen inside SQL.
        select:
          {t.account_id, fragment("coalesce(?, 'EUR')", t.currency),
           type(fragment("printf('%.2f', coalesce(sum(?), 0))", t.amount), :decimal)}
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn {account_id, currency, sum}, acc ->
        Map.update(acc, account_id, %{currency => sum}, &Map.put(&1, currency, sum))
      end)

    Account
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :sort, asc: :name)
    |> Repo.all()
    |> Enum.map(fn account ->
      balances = account_balances(account, Map.get(sums, account.id, %{}))
      own_currency = Finance.Money.default_currency(account.currency)

      own_balance =
        balances
        |> Enum.find_value(Decimal.new(0), fn
          {currency, balance} when currency == own_currency -> balance
          _ -> nil
        end)

      account
      |> Map.put(:transaction_count, Map.get(counts, account.id, 0))
      |> Map.put(:balances, balances)
      |> Map.put(:current_balance, own_balance)
    end)
  end

  # Salden je Währung (SPECIFICATION.md §6.11.1): the account's own currency
  # carries the balance anchor, foreign bookings add their own balance in
  # their own currency. Nothing is converted.
  defp account_balances(%Account{} = account, sums) do
    own_currency = Finance.Money.default_currency(account.currency)
    anchor = account.balance || Decimal.new(0)

    sums
    |> Map.put(own_currency, Decimal.add(anchor, Map.get(sums, own_currency, Decimal.new(0))))
    |> Enum.sort_by(fn {currency, _} -> {currency != own_currency, currency} end)
  end

  @doc """
  The display currency of the first account (manual sort, then name), as
  MoneyMoney's `currencyForChildren:` does for a group. Falls back to EUR when
  the user has no accounts yet.
  """
  @spec default_currency(%Scope{}) :: String.t()
  def default_currency(%Scope{} = scope) do
    Account
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :sort, asc: :name)
    |> limit(1)
    |> select([a], a.currency)
    |> Repo.one()
    |> Finance.Money.default_currency()
  end

  def get_account!(%Scope{} = scope, id),
    do: Repo.get_by!(Account, id: id, user_id: scope.user.id)

  def create_account(%Scope{} = scope, attrs) do
    %Account{user_id: scope.user.id}
    |> Account.changeset(attrs)
    |> Finance.AccountGroups.validate_own_group(scope.user.id)
    |> Repo.insert()
  end

  def update_account(%Account{} = account, attrs) do
    account
    |> Account.changeset(attrs)
    |> Finance.AccountGroups.validate_own_group(account.user_id)
    |> Repo.update()
  end

  @doc """
  Removes an account together with every transaction attached to it.

  This follows MoneyMoney's "Konto entfernen" (SPECIFICATION.md §6.2): the
  confirmation dialog warns that all transactions of the account are removed
  as well, so the deletion cascades explicitly instead of being blocked by
  the `transactions.account_id` foreign key. Related rows with their own
  `on_delete` rules (balance snapshots, calibrations, statements, standing
  and payment orders, direct-debit collections) are cleaned up by the
  database.

  Broadcasts one `{:transactions_bulk_updated, n}` so other views reload.
  """
  def delete_account(%Account{} = account) do
    result =
      Repo.transact(fn ->
        {count, _} =
          from(t in Transaction, where: t.account_id == ^account.id)
          |> Repo.delete_all()

        with {:ok, deleted} <- Repo.delete(account) do
          {:ok, {deleted, count}}
        end
      end)

    case result do
      {:ok, {deleted, count}} ->
        if count > 0,
          do: Finance.Transactions.broadcast(account.user_id, {:transactions_bulk_updated, count})

        remove_orphaned_bank_connection(account)
        {:ok, deleted}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # A bank connection with no accounts left has nothing to manage; removing
  # the last account also removes it (revoking the provider session first).
  defp remove_orphaned_bank_connection(%Account{bank_connection_id: nil}), do: :ok

  defp remove_orphaned_bank_connection(%Account{bank_connection_id: id}) do
    still_used? = Repo.exists?(from a in Account, where: a.bank_connection_id == ^id)

    with false <- still_used?,
         %BankConnection{} = connection <- Repo.get(BankConnection, id) do
      Finance.Banking.delete_connection(connection)
    else
      _ -> :ok
    end
  end

  def change_account(%Account{} = account, attrs \\ %{}) do
    Account.changeset(account, attrs)
  end

  @doc """
  Counts transactions that have no account assigned yet. Surfaced in the
  accounts UI so the user can decide whether the "assign-all-orphans"
  action is worth doing.
  """
  def count_unassigned_transactions(%Scope{} = scope) do
    Repo.aggregate(
      from(t in Transaction,
        where: t.user_id == ^scope.user.id and t.splitted != 1 and is_nil(t.account_id)
      ),
      :count,
      :id
    )
  end

  @doc """
  Assigns every transaction with `account_id IS NULL` to the given account.
  Returns the number of rows updated. Pragmatic backfill for the common
  case "I just enabled accounts and all my existing imports came from one
  bank" — no per-row checks, no UI prompts, single UPDATE.
  """
  def assign_unassigned_transactions(%Scope{} = scope, %Account{id: account_id}) do
    {count, _} =
      from(t in Transaction,
        where: t.user_id == ^scope.user.id and t.splitted != 1 and is_nil(t.account_id)
      )
      |> Repo.update_all(
        set: [account_id: account_id, updated_at: NaiveDateTime.utc_now(:second)]
      )

    count
  end

  alias Finance.Accounts.{User, UserToken, UserNotifier}

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  @doc """
  Non-raising variant of `get_user!/1`. Returns `nil` when the user is gone —
  used by background work that holds only a `user_id` and may run after the
  account was deleted.
  """
  def get_user(id), do: Repo.get(User, id)

  ## User registration

  @doc """
  Whether new accounts may be registered: always for the very first user,
  afterwards only with `:allow_registration` (`ALLOW_REGISTRATION=true` in
  production).
  """
  def registration_open? do
    Application.get_env(:finance, :allow_registration, false) or not Repo.exists?(User)
  end

  @doc """
  Registers a user.

  ## Examples

      iex> register_user(%{field: value})
      {:ok, %User{}}

      iex> register_user(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_user(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> Repo.insert()
    |> seed_default_groups_for_new_user()
  end

  @doc """
  Returns a changeset for the registration form (email + password).

  Used for live validation only: it neither hashes the password nor checks
  email uniqueness, both of which happen on the actual insert in
  `register_user_with_password/1`.
  """
  def change_user_registration(user, attrs \\ %{}) do
    user
    |> User.email_changeset(attrs, validate_unique: false)
    |> User.password_changeset(attrs, hash_password: false)
  end

  @doc """
  Registers a user with an email and password and immediately marks the account
  as confirmed, so no email confirmation step is required to use it.
  """
  def register_user_with_password(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> User.password_changeset(attrs)
    |> User.confirm_changeset()
    |> Repo.insert()
    |> seed_default_groups_for_new_user()
  end

  # Gives a freshly-registered user the default category set. Gated by
  # `:seed_default_labels` (disabled in tests so fixtures stay clean —
  # `seed_default_groups/1` is tested directly).
  defp seed_default_groups_for_new_user({:ok, user} = ok) do
    if Application.get_env(:finance, :seed_default_labels, true) do
      Finance.Transactions.seed_default_groups(Scope.for_user(user))
    end

    ok
  end

  defp seed_default_groups_for_new_user(other), do: other

  ## Settings

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, NaiveDateTime) do
    NaiveDateTime.after?(ts, NaiveDateTime.utc_now() |> NaiveDateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `Finance.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  See `Finance.Accounts.User.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## MCP tokens

  @doc """
  Creates a personal MCP access token for the user and returns
  `{encoded_token, user_token}`. Only the hash is stored, so the encoded
  token can be shown just once. `write: true` creates a token that may also
  change data; tokens are read-only by default.
  """
  def create_mcp_token(%User{} = user, opts \\ []) do
    {encoded_token, user_token} =
      UserToken.build_mcp_token(user, Keyword.get(opts, :write, false))

    {encoded_token, Repo.insert!(user_token)}
  end

  @doc """
  Returns the user owning the given encoded MCP token, or `nil`.
  """
  def get_user_by_mcp_token(token) when is_binary(token) do
    case verify_mcp_token(token) do
      {:ok, user, _write?} -> user
      :error -> nil
    end
  end

  @doc """
  Checks an encoded MCP token: `{:ok, user, write?}` or `:error`.
  """
  def verify_mcp_token(token) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_mcp_token_query(token),
         {%User{} = user, context} <- Repo.one(query) do
      {:ok, user, context == "mcp_write"}
    else
      _ -> :error
    end
  end

  @doc "`true` for an MCP token that may change data."
  def mcp_write_token?(%UserToken{context: context}), do: context == "mcp_write"

  @doc """
  Lists the user's MCP tokens, newest first.
  """
  def list_mcp_tokens(%User{id: user_id}) do
    Repo.all(
      from(t in UserToken,
        where: t.user_id == ^user_id and t.context in ^UserToken.mcp_contexts(),
        order_by: [desc: t.inserted_at, desc: t.id]
      )
    )
  end

  @doc """
  Revokes one of the user's MCP tokens.
  """
  def delete_mcp_token(%User{id: user_id}, id) do
    Repo.delete_all(
      from(t in UserToken,
        where: t.id == ^id and t.user_id == ^user_id and t.context in ^UserToken.mcp_contexts()
      )
    )

    :ok
  end

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
