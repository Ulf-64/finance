defmodule FinTS.Balance do
  @moduledoc """
  The booked balance of an account (`HISAL`).

    * `:amount` – signed `Decimal`
    * `:currency` – ISO 4217 code
    * `:date` – `Date` of the balance, `nil` if the bank sends none
  """

  defstruct [:amount, :currency, :date]

  @type t :: %__MODULE__{
          amount: Decimal.t(),
          currency: String.t() | nil,
          date: Date.t() | nil
        }
end
