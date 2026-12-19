defmodule FinTS.Transaction do
  @moduledoc """
  A booked or pending account transaction from a camt or MT940 statement.

    * `:external_id` – stable id: the bank reference, otherwise a hash of
      date, amount, name and purpose
    * `:booking_date`, `:value_date` – `Date`; `:value_date` may be `nil`
    * `:amount` – signed `Decimal`, negative for outgoing payments
    * `:currency` – ISO 4217 code
    * `:payee` – counterparty of an outgoing payment
    * `:payer` – counterparty of an incoming payment
    * `:iban` – counterparty IBAN, if the bank sends it
    * `:purpose` – remittance information
    * `:transaction_type` – the bank's booking text
    * `:end_to_end_reference`, `:customer_reference` – SEPA references
    * `:status` – `:booked` or `:pending`
    * `:raw` – source-specific fields with string keys; `"source"` is
      `"camt"` or `"mt940"`
  """

  defstruct [
    :external_id,
    :booking_date,
    :value_date,
    :amount,
    :currency,
    :payee,
    :payer,
    :iban,
    :purpose,
    :transaction_type,
    :end_to_end_reference,
    :customer_reference,
    status: :booked,
    raw: %{}
  ]

  @type t :: %__MODULE__{
          external_id: String.t(),
          booking_date: Date.t(),
          value_date: Date.t() | nil,
          amount: Decimal.t(),
          currency: String.t() | nil,
          payee: String.t() | nil,
          payer: String.t() | nil,
          iban: String.t() | nil,
          purpose: String.t() | nil,
          transaction_type: String.t() | nil,
          end_to_end_reference: String.t() | nil,
          customer_reference: String.t() | nil,
          status: :booked | :pending,
          raw: %{optional(String.t()) => term()}
        }
end
