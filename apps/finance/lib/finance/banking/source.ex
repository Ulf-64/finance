defmodule Finance.Banking.Source do
  @moduledoc """
  Behaviour for a PSD2 account-information provider.

  Implementations handle the provider-specific auth/session flow; the rest of
  the application only deals with the normalized maps documented here.

  Swapped via `config :finance, :banking_source, ...` — `EnableBanking` in
  dev/prod, a stub in tests (no network, no real consent).
  """

  @type provider_account :: %{
          optional(:uid) => String.t(),
          optional(:name) => String.t(),
          optional(:currency) => String.t(),
          optional(:cash_account_type) => String.t(),
          optional(:account_id) => map(),
          optional(:product) => String.t(),
          optional(:details) => String.t()
        }

  @callback provider() :: String.t()

  @callback list_aspsps(country :: String.t()) :: {:ok, [map()]} | {:error, term()}

  @callback start_auth(aspsp :: map(), redirect_url :: String.t(), state :: String.t()) ::
              {:ok, %{url: String.t()}} | {:error, term()}

  @callback complete_auth(code :: String.t()) ::
              {:ok,
               %{
                 session_id: String.t(),
                 valid_until: DateTime.t() | nil,
                 accounts: [provider_account]
               }}
              | {:error, term()}

  @callback fetch_balances(account_uid :: String.t()) :: {:ok, map()} | {:error, term()}

  @callback fetch_transactions(account_uid :: String.t(), opts :: keyword()) ::
              {:ok, %{transactions: [map()], continuation_key: String.t() | nil}}
              | {:error, term()}

  @callback delete_session(session_id :: String.t()) :: :ok | {:error, term()}

  @doc "Returns the configured banking source module."
  def impl, do: Application.get_env(:finance, :banking_source, Finance.Banking.EnableBanking)
end
