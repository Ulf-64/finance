defmodule Finance.Banking.BrokerLogins do
  @moduledoc """
  Remembers the credentials of the broker and bank logins without FinTS
  (Comdirect, Trade Republic, Hanseatic Bank) the same way as for FinTS:
  the login id is stored in the database, the PIN or password only in
  `Finance.Banking.PinCache` (memory, 24 hours).
  """

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Banking.{BrokerLogin, PinCache}
  alias Finance.Repo

  @doc "The stored login id for `provider`, or `nil`."
  @spec login_id(Scope.t(), String.t()) :: String.t() | nil
  def login_id(%Scope{} = scope, provider) do
    Repo.one(
      from login in BrokerLogin,
        where: login.user_id == ^scope.user.id and login.provider == ^provider,
        select: login.login_id
    )
  end

  @doc "The cached PIN for `provider`, or `nil`."
  @spec pin(Scope.t(), String.t()) :: String.t() | nil
  def pin(%Scope{} = scope, provider), do: PinCache.fetch(pin_key(scope, provider))

  @doc "Whether a PIN for `provider` is cached."
  @spec pin_cached?(Scope.t(), String.t()) :: boolean()
  def pin_cached?(%Scope{} = scope, provider), do: PinCache.cached?(pin_key(scope, provider))

  @doc """
  Stores `login_id` and caches `pin` after a successful login.
  """
  @spec remember(Scope.t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, Ecto.Changeset.t()}
  def remember(%Scope{} = scope, provider, login_id, pin) when is_binary(pin) do
    login =
      Repo.get_by(BrokerLogin, user_id: scope.user.id, provider: provider) ||
        %BrokerLogin{user_id: scope.user.id}

    # The debug query log would show the login id as a parameter.
    with {:ok, _login} <-
           login
           |> BrokerLogin.changeset(%{provider: provider, login_id: login_id})
           |> Repo.insert_or_update(log: false) do
      PinCache.put(pin_key(scope, provider), pin)
    end
  end

  @doc "Forgets the cached PIN for `provider`; the login id stays."
  @spec forget_pin(Scope.t(), String.t()) :: :ok
  def forget_pin(%Scope{} = scope, provider), do: PinCache.delete(pin_key(scope, provider))

  defp pin_key(%Scope{user: user}, provider), do: {user.id, {:broker, provider}}
end
