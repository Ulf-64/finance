defmodule Finance.Tax.Germany do
  @moduledoc """
  German tax on capital gains (Abgeltungsteuer) for one calendar year,
  applied to the sales from `Finance.Tax.Fifo`. Estimate, not tax advice.

  Rules (checked 2026-12-09):

    * 25 % flat tax plus 5.5 % solidarity surcharge on the tax. With church
      tax the flat tax is reduced to `income / (4 + k)` and church tax is
      `k × tax`, `k` being 0.08 or 0.09 (§ 32d Abs. 1 EStG).
    * Two loss pots: losses from shares offset only gains from shares; all
      other losses offset any capital income (§ 20 Abs. 6 EStG). Interest,
      dividends, fund distributions and Vorabpauschalen go into the general pot.
    * Teilfreistellung for funds: 30 % equity fund, 15 % mixed fund, on gains,
      losses, distributions and Vorabpauschalen alike (§ 20 InvStG). Fund results then go into the general pot.
    * Sparer-Pauschbetrag 1,000 EUR, 2,000 EUR jointly assessed (§ 20 Abs. 9 EStG).

  Sources:

    * https://www.gesetze-im-internet.de/estg/__32d.html
    * https://www.gesetze-im-internet.de/estg/__20.html
    * https://www.gesetze-im-internet.de/invstg_2018/__20.html
  """

  @checked ~D[2026-12-09]
  @flat_rate Decimal.new("0.25")
  @soli_rate Decimal.new("0.055")
  @exemption_rates %{
    "equity" => Decimal.new("0.30"),
    "mixed" => Decimal.new("0.15"),
    "none" => Decimal.new("0")
  }
  # A fund whose class the user has not set is treated as an equity fund.
  @default_fund_class "equity"

  def checked, do: @checked

  @doc "Sparer-Pauschbetrag for the assessment."
  def allowance(%{joint: true}), do: Decimal.new(2000)
  def allowance(_settings), do: Decimal.new(1000)

  @doc """
  Estimates the tax of `year` from FIFO `sales` and capital `incomes` (all
  years; only those of `year` count). An income is a map with `received_on`,
  `kind` (`"interest"`, `"dividend"`, `"distribution"`, `"vorabpauschale"`), `isin`, `gross_eur`
  and `tax_withheld_eur` (may be `nil`), like `Finance.CapitalIncome`.

  `settings`:

    * `:joint` – jointly assessed (default `false`)
    * `:church_rate` – `nil`, `Decimal.new("0.08")` or `Decimal.new("0.09")`
    * `:fund_classes` – `%{isin => "equity" | "mixed" | "none"}`
    * `:carry_in` – `%{share: Decimal, other: Decimal}` loss carry-forward
      from the previous year (positive amounts)

  Sales without a gain (status `:unknown`) are left out and counted in
  `:unknown_sales`; `:estimated?` is true when an estimated sale is included.
  """
  def estimate(year, sales, settings \\ %{}, incomes \\ []) do
    sales = Enum.filter(sales, &(&1.trade.executed_at.year == year))
    incomes = Enum.filter(incomes, &(&1.received_on.year == year))
    {known, unknown} = Enum.split_with(sales, &(not is_nil(&1.gain_eur)))
    fund_classes = Map.get(settings, :fund_classes, %{})
    carry_in = Map.get(settings, :carry_in, %{})

    {share_sales, other_sales} = Enum.split_with(known, &(&1.trade.asset_class == "share"))

    share_gains = share_sales |> Enum.map(& &1.gain_eur) |> sum_positive()
    share_losses = share_sales |> Enum.map(& &1.gain_eur) |> sum_negative()

    other_results = Enum.map(other_sales, &after_exemption(&1, fund_classes))
    exempt = other_results |> Enum.map(&elem(&1, 1)) |> Enum.reduce(zero(), &Decimal.add/2)
    other_gains = other_results |> Enum.map(&elem(&1, 0)) |> sum_positive()
    other_losses = other_results |> Enum.map(&elem(&1, 0)) |> sum_negative()

    income_results = Enum.map(incomes, &income_after_exemption(&1, fund_classes))
    capital_income = income_results |> Enum.map(&elem(&1, 0)) |> sum()
    exempt = Decimal.add(exempt, income_results |> Enum.map(&elem(&1, 1)) |> sum())
    withheld = incomes |> Enum.map(&(&1.tax_withheld_eur || zero())) |> sum()

    share_net =
      share_gains |> Decimal.sub(share_losses) |> Decimal.sub(Map.get(carry_in, :share, zero()))

    other_net =
      other_gains
      |> Decimal.add(capital_income)
      |> Decimal.sub(other_losses)
      |> Decimal.sub(Map.get(carry_in, :other, zero()))

    # Share losses stay in their pot; general losses may offset share gains.
    share_part = max_zero(share_net)
    total = Decimal.add(share_part, other_net)
    income = max_zero(total)

    allowance = allowance(settings)
    allowance_used = Decimal.min(income, allowance)
    taxable = Decimal.sub(income, allowance_used)

    %{
      year: year,
      share: %{gains: share_gains, losses: share_losses, net: share_net},
      other: %{
        gains: other_gains,
        losses: other_losses,
        income: capital_income,
        exempt: exempt,
        net: other_net
      },
      income: income,
      allowance: allowance,
      allowance_used: allowance_used,
      allowance_left: Decimal.sub(allowance, allowance_used),
      taxable: taxable,
      tax: tax(taxable, Map.get(settings, :church_rate)),
      withheld: withheld,
      carry_forward: %{
        share: max_zero(Decimal.negate(share_net)),
        other: max_zero(Decimal.negate(total))
      },
      estimated?: Enum.any?(known, &(&1.status == :estimated)),
      unknown_sales: length(unknown)
    }
  end

  @doc "Teilfreistellung rate of a fund class (`nil` means not set by the user)."
  def exemption_rate(nil), do: Map.fetch!(@exemption_rates, @default_fund_class)
  def exemption_rate(fund_class), do: Map.fetch!(@exemption_rates, fund_class)

  @doc """
  Flat tax, solidarity surcharge and church tax on `taxable`, each rounded to
  cents; `total` is rounded from the unrounded parts.
  """
  def tax(taxable, church_rate \\ nil) do
    base =
      case church_rate do
        nil -> Decimal.mult(taxable, @flat_rate)
        k -> Decimal.div(taxable, Decimal.add(4, k))
      end

    soli = Decimal.mult(base, @soli_rate)
    church = if church_rate, do: Decimal.mult(base, church_rate), else: zero()

    %{
      income_tax: cents(base),
      soli: cents(soli),
      church: cents(church),
      total: cents(base |> Decimal.add(soli) |> Decimal.add(church))
    }
  end

  # Non-share sales: funds are reduced by their Teilfreistellung.
  # Returns {taxable result, exempt part}.
  defp after_exemption(%{trade: %{asset_class: "fund", isin: isin}, gain_eur: gain}, classes) do
    exempt = Decimal.mult(gain, exemption_rate(Map.get(classes, isin)))
    {Decimal.sub(gain, exempt), exempt}
  end

  defp after_exemption(%{gain_eur: gain}, _classes), do: {gain, zero()}

  # Fund distributions and Vorabpauschalen are reduced by their
  # Teilfreistellung like fund gains.
  defp income_after_exemption(%{kind: kind, isin: isin, gross_eur: gross}, classes)
       when kind in ["distribution", "vorabpauschale"] do
    exempt = Decimal.mult(gross, exemption_rate(Map.get(classes, isin)))
    {Decimal.sub(gross, exempt), exempt}
  end

  defp income_after_exemption(%{gross_eur: gross}, _classes), do: {gross, zero()}

  defp sum(values), do: Enum.reduce(values, zero(), &Decimal.add/2)

  defp sum_positive(values),
    do: values |> Enum.filter(&Decimal.gt?(&1, 0)) |> Enum.reduce(zero(), &Decimal.add/2)

  defp sum_negative(values),
    do:
      values
      |> Enum.filter(&Decimal.lt?(&1, 0))
      |> Enum.reduce(zero(), &Decimal.add/2)
      |> Decimal.negate()

  defp max_zero(value), do: if(Decimal.gt?(value, 0), do: value, else: zero())
  defp cents(value), do: Decimal.round(value, 2)
  defp zero, do: Decimal.new(0)
end
