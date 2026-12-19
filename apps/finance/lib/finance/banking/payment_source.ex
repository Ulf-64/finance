defmodule Finance.Banking.PaymentSource do
  @moduledoc """
  Behaviour for a PSD2 payment-initiation provider (PIS).

  Implementations translate the normalized payment map built by
  `Finance.Payments` into the provider's request format. PSD2 payment
  initiation only covers credit transfers; direct debits are not part of PIS.

  Swapped via `config :finance, :payment_source, ...` — `EnableBanking` in
  dev/prod, a stub in tests (no network, no real money).
  """

  @type transaction :: %{
          name: String.t(),
          iban: String.t(),
          bic: String.t() | nil,
          amount: Decimal.t(),
          currency: String.t(),
          remittance: String.t() | nil,
          end_to_end_id: String.t() | nil,
          requested_execution_date: Date.t() | nil
        }

  @type payment_request :: %{
          aspsp: %{name: String.t(), country: String.t()},
          payment_type: String.t(),
          redirect_url: String.t(),
          state: String.t(),
          debtor: %{iban: String.t() | nil, name: String.t() | nil},
          transactions: [transaction()]
        }

  @type started :: %{
          payment_id: String.t(),
          url: String.t(),
          status: String.t() | nil
        }

  @type payment_state :: %{
          status: String.t() | nil,
          final_status: boolean(),
          status_reason: String.t() | nil,
          raw: map()
        }

  @callback start_payment(payment_request()) :: {:ok, started} | {:error, term()}
  @callback fetch_payment(payment_id :: String.t()) :: {:ok, payment_state} | {:error, term()}

  @callback delete_payment(payment_id :: String.t()) :: :ok | {:error, term()}

  @doc "Returns the configured implementation."
  def impl do
    Application.get_env(:finance, :payment_source, Finance.Banking.EnableBanking)
  end
end
