defmodule FinanceWeb.Format do
  @moduledoc """
  Display formatters used across LiveViews and templates.

  Centralized so amounts look the same everywhere (Transactions, Reports,
  Subscriptions, Budgets, …) and there's exactly one place to change locale
  conventions later. Imported in `FinanceWeb.html_helpers/0`, so templates
  can call `Format.amount(...)` directly.

  Amounts are values (SPECIFICATION.md §6.11): pass the booking's currency
  where it can differ from EUR. Sums across currencies are rendered with
  `sums/1`.
  """

  alias Finance.Money

  @doc """
  German-locale currency: thousand separator `.`, decimal separator `,`,
  always two decimal places, suffix ` €`. `nil` renders as the em-dash.

      iex> FinanceWeb.Format.amount(Decimal.new("-1234.5"))
      "-1.234,50 €"

      iex> FinanceWeb.Format.amount(Decimal.new("0"))
      "0,00 €"

      iex> FinanceWeb.Format.amount(nil)
      "—"
  """
  @spec amount(Decimal.t() | nil) :: String.t()
  def amount(amount), do: amount(amount, "EUR")

  @doc """
  Like `amount/1` for an explicit currency.

      iex> FinanceWeb.Format.amount(Decimal.new("99.5"), "USD")
      "99,50 USD"
  """
  @spec amount(Decimal.t() | nil, String.t() | nil, keyword()) :: String.t()
  def amount(amount, currency, opts \\ []), do: Money.format(amount, currency, opts)

  @doc """
  Like `amount/1` but prefixes positive values with `+` (and `0` shows as
  `+0,00 €`). Useful in summary cards where direction matters.

      iex> FinanceWeb.Format.signed_amount(Decimal.new("2500"))
      "+2.500,00 €"

      iex> FinanceWeb.Format.signed_amount(Decimal.new("-9.99"))
      "-9,99 €"
  """
  @spec signed_amount(Decimal.t() | nil) :: String.t()
  def signed_amount(amount), do: signed_amount(amount, "EUR")

  @spec signed_amount(Decimal.t() | nil, String.t() | nil) :: String.t()
  def signed_amount(nil, _currency), do: "—"

  def signed_amount(%Decimal{} = d, currency) do
    if Decimal.negative?(d), do: amount(d, currency), else: "+" <> amount(d, currency)
  end

  @doc """
  Renders per-currency totals side by side.

      iex> FinanceWeb.Format.sums([{"EUR", Decimal.new("100")}, {"USD", Decimal.new("25")}])
      "100,00 € + 25,00 USD"
  """
  @spec sums([{String.t(), Decimal.t()}]) :: String.t()
  def sums(entries), do: Money.format_sums(entries)
end
