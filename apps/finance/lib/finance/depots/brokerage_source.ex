defmodule Finance.Depots.BrokerageSource do
  @moduledoc """
  Behaviour for pulling depots/positions and, where the provider supports it,
  ledger accounts. Two-phase because real providers require an interactive 2FA
  approval between login and data retrieval:

    1. `login/2` authenticates and requests a TAN challenge (e.g. an SMS for
       mobileTAN). Returns an opaque `session` map carrying the in-flight
       tokens/ids.
    2. The user receives the TAN (SMS) or approves the push.
    3. `fetch/3` activates the session with the entered TAN (`nil` for push
       procedures) and returns one part: `:depots` yields the depots with
       their positions, `:accounts` a normalized ledger payload with
       accounts, balances and transactions. Accounts and depots are synced
       from different pages, so each run only reads what it needs.

  Comdirect implements only `:depots`; its accounts and bookings come from
  FinTS. Trade Republic still implements both parts.

  Swapped via `config :finance, :brokerage_source, ...` — `ComdirectClient` in
  dev/prod, a stub in tests (no network, no real credentials).
  """

  @type session :: map()

  @type position :: %{
          name: String.t(),
          isin: String.t() | nil,
          wkn: String.t() | nil,
          type: String.t(),
          quantity: Decimal.t(),
          current_price: Decimal.t() | nil,
          currency: String.t(),
          price_updated_at: DateTime.t() | nil,
          purchase_price: Decimal.t() | nil
        }

  @type depot :: %{external_id: String.t(), display_id: String.t(), positions: [position]}

  @type part :: :accounts | :depots

  @type result :: %{depots: [depot]} | %{ledger: map()}

  @callback login(zugangsnummer :: String.t(), pin :: String.t()) ::
              {:ok, session} | {:error, term()}

  @callback fetch(session, tan :: String.t() | nil, part) :: {:ok, result} | {:error, term()}

  @doc "Returns the configured brokerage source module."
  def impl, do: Application.get_env(:finance, :brokerage_source, Finance.Depots.ComdirectClient)
end
