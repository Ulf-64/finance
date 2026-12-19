defmodule Finance.Money do
  @moduledoc """
  German-locale amount formatting for text produced *inside* the domain app —
  the push notifications in `Finance.Notifications.Alert` and
  `Finance.Contracts.PriceAlert` — and the currency value helpers for the app.

  Amounts are values: a number plus an ISO-4217 currency
  (SPECIFICATION.md §6.11). Nothing is converted to a lead currency —
  amounts keep the currency they were booked in, and sums are formed per
  currency and shown side by side (`format_sums/1`).

  EUR is the application default: rows without a currency (older imports)
  and accounts without one count as EUR. Only EUR gets a currency sign; other
  currencies are shown with their ISO code (`1.234,50 USD`), which is also
  what the German locale does for currencies without a dedicated sign.

  Deliberately separate from `FinanceWeb.Format`, which does the same job for
  templates: `finance_web` depends on `finance`, not the other way round, so
  the domain can't reach for the web formatter.
  """

  @default_currency "EUR"

  ## Currency values

  @doc "The currency of `value`, defaulting to EUR."
  @spec currency_of(map() | nil) :: String.t()
  def currency_of(nil), do: @default_currency
  def currency_of(%{currency: currency}), do: default_currency(currency)
  def currency_of(currency) when is_binary(currency), do: default_currency(currency)

  @doc """
  Falls back to EUR for `nil`/blank, so pre-currency rows keep their meaning.
  """
  @spec default_currency(String.t() | nil) :: String.t()
  def default_currency(nil), do: @default_currency
  def default_currency(""), do: @default_currency
  def default_currency(currency) when is_binary(currency), do: currency

  @doc """
  Currency sign used in formatted amounts: `€` for EUR, the ISO code
  otherwise. ISO codes are unambiguous and need no per-currency table.
  """
  @spec symbol(String.t() | nil) :: String.t()
  def symbol(nil), do: symbol(@default_currency)
  def symbol(""), do: symbol(@default_currency)
  def symbol("EUR"), do: "€"
  def symbol(currency) when is_binary(currency), do: currency

  ## Amounts

  @doc """
  Formats `amount` in German locale: thousand separator `.`, decimal
  separator `,`, two decimal places, currency suffix.

  Options:
    * `:show_currency` — `false` omits the currency sign (used in single
      currency lists). Defaults to `true`.

      iex> Finance.Money.format(Decimal.new("-1234.5"))
      "-1.234,50 €"

      iex> Finance.Money.format(nil)
      "—"

      iex> Finance.Money.format(Decimal.new("250"), "USD")
      "250,00 USD"

      iex> Finance.Money.format(Decimal.new("250"), "EUR", show_currency: false)
      "250,00"
  """
  @spec format(Decimal.t() | nil, String.t() | nil, keyword()) :: String.t()
  def format(amount, currency \\ @default_currency, opts \\ [])

  def format(nil, _currency, _opts), do: "—"

  def format(%Decimal{} = amount, currency, opts) do
    number =
      amount
      |> Decimal.round(2)
      |> Decimal.to_string(:normal)
      |> german_number()

    if Keyword.get(opts, :show_currency, true) do
      case symbol(currency) do
        "€" -> number <> " €"
        code -> number <> " " <> code
      end
    else
      number
    end
  end

  @doc """
  Like `format/1` but keeps an explicit `+` on non-negative values.

      iex> Finance.Money.format_signed(Decimal.new("12"))
      "+12,00 €"

      iex> Finance.Money.format_signed(Decimal.new("12"), "USD")
      "+12,00 USD"
  """
  @spec format_signed(Decimal.t() | nil) :: String.t()
  def format_signed(amount), do: format_signed(amount, @default_currency)

  @spec format_signed(Decimal.t() | nil, String.t() | nil) :: String.t()
  def format_signed(nil, _currency), do: "—"

  def format_signed(%Decimal{} = amount, currency) do
    if Decimal.negative?(amount),
      do: format(amount, currency),
      else: "+" <> format(amount, currency)
  end

  @doc """
  Renders an exchange rate with up to four decimal places, at least two.

      iex> Finance.Money.format_rate(Decimal.new("1.0812"))
      "1,0812"

      iex> Finance.Money.format_rate(Decimal.new("1.5"))
      "1,50"
  """
  @spec format_rate(Decimal.t() | nil) :: String.t() | nil
  def format_rate(nil), do: nil

  def format_rate(%Decimal{} = rate) do
    rate
    |> Decimal.round(4)
    |> Decimal.to_string(:normal)
    |> then(fn string ->
      case String.split(string, ".") do
        [whole, frac] ->
          frac = frac |> String.trim_trailing("0") |> String.pad_trailing(2, "0")
          whole <> "," <> frac

        [whole] ->
          whole <> ",00"
      end
    end)
  end

  ## Sums per currency

  @doc """
  Sums `rows` per currency using `fun` for the amount and returns
  `[{currency, total}]`, EUR first, then alphabetically.

      iex> rows = [
      ...>   %{amount: Decimal.new("10"), currency: "EUR"},
      ...>   %{amount: Decimal.new("5"), currency: "USD"},
      ...>   %{amount: Decimal.new("2.5"), currency: "EUR"}
      ...> ]
      iex> Finance.Money.sum_by_currency(rows, & &1.amount)
      [{"EUR", Decimal.new("12.5")}, {"USD", Decimal.new("5")}]
  """
  @spec sum_by_currency(Enumerable.t(), (term() -> Decimal.t())) :: [
          {String.t(), Decimal.t()}
        ]
  def sum_by_currency(rows, fun) do
    rows
    |> Enum.reduce(%{}, fn row, acc ->
      currency = currency_of(row)
      Map.update(acc, currency, fun.(row), &Decimal.add(&1, fun.(row)))
    end)
    |> Enum.sort_by(fn {currency, _} -> {currency != @default_currency, currency} end)
  end

  @doc """
  Renders `[{currency, total}]` side by side, joined with ` + `.
  A single total still carries its currency; an empty list reads `0,00 €`.

      iex> Finance.Money.format_sums([{"EUR", Decimal.new("1234.5")}, {"USD", Decimal.new("50")}])
      "1.234,50 € + 50,00 USD"

      iex> Finance.Money.format_sums([{"EUR", Decimal.new("12.5")}])
      "12,50 €"
  """
  @spec format_sums([{String.t(), Decimal.t()}]) :: String.t()
  def format_sums([]), do: format(Decimal.new(0), @default_currency)

  def format_sums(entries) do
    entries
    |> Enum.map(fn {currency, total} -> format(total, currency) end)
    |> Enum.join(" + ")
  end

  ## Other text helpers

  @doc """
  A percentage with one decimal place and an explicit sign.

      iex> Finance.Money.format_percent(73.5)
      "+73,5 %"
  """
  @spec format_percent(float() | nil) :: String.t()
  def format_percent(nil), do: "—"

  def format_percent(value) when is_float(value) do
    sign = if value > 0, do: "+", else: ""
    sign <> String.replace(:erlang.float_to_binary(value, decimals: 1), ".", ",") <> " %"
  end

  @doc """
  German long-form month and year, for message context lines.

      iex> Finance.Money.month_label(~D[2026-07-01])
      "Juli 2026"
  """
  @spec month_label(Date.t()) :: String.t()
  def month_label(%Date{} = date), do: "#{month_name(date.month)} #{date.year}"

  @doc """
  Label of the budget period containing `date`, depending on the interval.

      iex> Finance.Money.budget_period_label("monthly", ~D[2026-11-15])
      "November 2026"
      iex> Finance.Money.budget_period_label("quarterly", ~D[2026-11-15])
      "Q4 2026"
      iex> Finance.Money.budget_period_label("yearly", ~D[2026-11-15])
      "2026"
  """
  @spec budget_period_label(String.t(), Date.t()) :: String.t()
  def budget_period_label("quarterly", %Date{year: year, month: month}),
    do: "Q#{div(month - 1, 3) + 1} #{year}"

  def budget_period_label("yearly", %Date{year: year}), do: Integer.to_string(year)
  def budget_period_label(_monthly, %Date{} = date), do: month_label(date)

  @doc """
  Stable key of the budget period containing `date`, for alert deduplication:
  `2026-11`, `2026-Q4` or `2026`.
  """
  @spec budget_period_key(String.t(), Date.t()) :: String.t()
  def budget_period_key("quarterly", %Date{year: year, month: month}),
    do: "#{year}-Q#{div(month - 1, 3) + 1}"

  def budget_period_key("yearly", %Date{year: year}), do: Integer.to_string(year)

  def budget_period_key(_monthly, %Date{year: year, month: month}),
    do: "#{year}-#{String.pad_leading(Integer.to_string(month), 2, "0")}"

  @doc """
      iex> Finance.Money.date(~D[2026-07-28])
      "28.07.2026"
  """
  @spec date(Date.t()) :: String.t()
  def date(%Date{} = date), do: Calendar.strftime(date, "%d.%m.%Y")

  defp month_name(1), do: "Januar"
  defp month_name(2), do: "Februar"
  defp month_name(3), do: "März"
  defp month_name(4), do: "April"
  defp month_name(5), do: "Mai"
  defp month_name(6), do: "Juni"
  defp month_name(7), do: "Juli"
  defp month_name(8), do: "August"
  defp month_name(9), do: "September"
  defp month_name(10), do: "Oktober"
  defp month_name(11), do: "November"
  defp month_name(12), do: "Dezember"

  # "-1234.50" -> "-1.234,50"
  defp german_number("-" <> rest), do: "-" <> german_number(rest)

  defp german_number(str) do
    {whole, frac} =
      case String.split(str, ".") do
        [whole] -> {whole, "00"}
        [whole, frac] -> {whole, String.pad_trailing(frac, 2, "0")}
      end

    thousands(whole) <> "," <> frac
  end

  defp thousands(num) do
    num
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1.")
    |> String.reverse()
  end
end
