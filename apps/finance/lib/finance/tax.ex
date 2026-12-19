defmodule Finance.Tax do
  @moduledoc """
  The Tax context: the user's tax-relevant data that is not part of a depot's
  positions, such as the fund class per security and the assessment settings.
  The rules themselves live in `Finance.Tax.Germany`, the lot matching in
  `Finance.Tax.Fifo`.
  """
  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.CapitalIncomes
  alias Finance.Depot
  alias Finance.FundClass
  alias Finance.Holding
  alias Finance.Repo
  alias Finance.Settings
  alias Finance.Tax.Fifo
  alias Finance.Tax.Germany
  alias Finance.Trade
  alias Finance.Trades

  @fund_holding_types ~w(ETF Fonds)

  @doc """
  The settings `Finance.Tax.Germany.estimate/3` expects: joint assessment,
  church tax rate and fund classes.
  """
  def settings(%Scope{} = scope) do
    setting = Settings.get_settings(scope)

    %{
      joint: setting.tax_joint,
      church_rate: church_rate(setting.church_tax),
      fund_classes: fund_classes(scope)
    }
  end

  defp church_rate("8"), do: Decimal.new("0.08")
  defp church_rate("9"), do: Decimal.new("0.09")
  defp church_rate(_none), do: nil

  @doc "The user's fund classes as `%{isin => fund_class}`."
  def fund_classes(%Scope{} = scope) do
    from(f in FundClass, where: f.user_id == ^scope.user.id, select: {f.isin, f.fund_class})
    |> Repo.all()
    |> Map.new()
  end

  @doc "Sets the fund class of `isin`, replacing an earlier choice."
  def put_fund_class(%Scope{} = scope, isin, fund_class) do
    %FundClass{user_id: scope.user.id}
    |> FundClass.changeset(%{isin: isin, fund_class: fund_class})
    |> Repo.insert(
      on_conflict: {:replace, [:fund_class, :updated_at]},
      conflict_target: [:user_id, :isin]
    )
  end

  @doc """
  The funds the user holds or has traded, as `[%{isin, name}]` sorted by name:
  the securities a fund class can be set for.
  """
  def list_funds(%Scope{} = scope) do
    held =
      from(h in Holding,
        join: d in assoc(h, :depot),
        where: d.user_id == ^scope.user.id and h.type in @fund_holding_types,
        where: not is_nil(h.isin),
        select: %{isin: h.isin, name: h.name}
      )
      |> Repo.all()

    traded =
      from(t in Trade,
        join: d in assoc(t, :depot),
        where: d.user_id == ^scope.user.id and t.asset_class == "fund",
        select: %{isin: t.isin, name: t.name}
      )
      |> Repo.all()

    (held ++ traded)
    |> Enum.uniq_by(& &1.isin)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  @doc """
  Sets the Freistellungsauftrag of the user's depots from
  `%{depot_id => amount}` (amount `""` or `nil` clears it). All or nothing.
  """
  def update_exemption_orders(%Scope{} = scope, amounts) when is_map(amounts) do
    depots =
      from(d in Depot, where: d.user_id == ^scope.user.id)
      |> Repo.all()
      |> Map.new(&{to_string(&1.id), &1})

    Repo.transaction(fn ->
      Enum.each(amounts, fn {id, amount} ->
        with %Depot{} = depot <- Map.get(depots, to_string(id)),
             {:error, changeset} <-
               depot
               |> Depot.exemption_changeset(%{exemption_order_eur: blank_to_nil(amount)})
               |> Repo.update() do
          Repo.rollback(changeset)
        end
      end)
    end)
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  ## Estimate

  @doc """
  FIFO result over all of the user's trades (see `Finance.Tax.Fifo`), with the
  current holdings as opening positions for history the broker did not deliver.
  """
  def realized(%Scope{} = scope) do
    Fifo.match(Trades.list_trades(scope), positions: positions(scope))
  end

  @doc """
  The tax estimate of `year` plus its sales and capital incomes, newest first:

      %{year:, years:, estimate:, sales:, incomes:}

  `years` are all years with sales or incomes (for the year selector). Losses
  carried forward are chained from the first of these years, so an earlier
  year's losses reduce this year's gains.
  """
  def year_report(%Scope{} = scope, year) do
    %{sales: sales} = realized(scope)
    incomes = incomes(scope)
    settings = settings(scope)
    years = years(sales, incomes)

    %{
      year: year,
      years: Enum.sort(years, :desc),
      estimate: estimate_with_carry(year, sales, settings, years, incomes),
      sales: sales |> Enum.filter(&(&1.trade.executed_at.year == year)) |> Enum.reverse(),
      incomes: incomes |> Enum.filter(&(&1.received_on.year == year)) |> Enum.reverse()
    }
  end

  defp years(sales, incomes) do
    (Enum.map(sales, & &1.trade.executed_at.year) ++ Enum.map(incomes, & &1.received_on.year))
    |> Enum.uniq()
  end

  @doc """
  How much of the Sparer-Pauschbetrag `year` has used, overall and per depot:

      %{year:, allowance:, used:, left:, depots: [%{depot:, income:, exemption_order:, over?:}]}

  A depot's `income` is its own netted result of the year (its bank nets per
  depot) including its interest, dividends and distributions; `over?` means
  it exceeds the depot's Freistellungsauftrag, so the bank withholds tax.
  Only depots with income or a Freistellungsauftrag are listed.
  """
  def allowance_status(%Scope{} = scope, year \\ Date.utc_today().year) do
    %{sales: sales} = realized(scope)
    incomes = incomes(scope)
    settings = settings(scope)
    estimate = estimate_with_carry(year, sales, settings, years(sales, incomes), incomes)
    sales_by_depot = Enum.group_by(sales, & &1.trade.depot_id)
    incomes_by_depot = Enum.group_by(incomes, & &1.depot_id)

    depots =
      from(d in Depot, where: d.user_id == ^scope.user.id, order_by: d.name)
      |> Repo.all()
      |> Enum.map(fn depot ->
        income =
          Germany.estimate(
            year,
            Map.get(sales_by_depot, depot.id, []),
            settings,
            Map.get(incomes_by_depot, depot.id, [])
          ).income

        order = depot.exemption_order_eur || Decimal.new(0)

        %{
          depot: depot,
          income: income,
          exemption_order: depot.exemption_order_eur,
          over?: Decimal.gt?(income, order)
        }
      end)
      |> Enum.filter(&(Decimal.gt?(&1.income, 0) or &1.exemption_order != nil))

    %{
      year: year,
      allowance: estimate.allowance,
      used: estimate.allowance_used,
      left: estimate.allowance_left,
      depots: depots
    }
  end

  @doc """
  Simulates selling `quantity` units of a holding today, at `price` (in the
  holding's currency; default its current price). Nothing is stored.

  Returns `{:ok, %{sale:, tax_before:, tax_after:, extra_tax:}}` where `sale`
  is the FIFO sale (lots, gain, status) and the taxes are this year's
  estimated totals without and with the sale; or `{:error, reason}` with
  reason `:invalid_quantity`, `:quantity_exceeds_position`, `:no_price` or
  `:no_isin`.
  """
  def simulate_sale(%Scope{} = scope, %Holding{} = holding, quantity, price \\ nil) do
    price = price || holding.current_price

    cond do
      is_nil(holding.isin) -> {:error, :no_isin}
      is_nil(quantity) or not Decimal.gt?(quantity, 0) -> {:error, :invalid_quantity}
      Decimal.gt?(quantity, holding.quantity) -> {:error, :quantity_exceeds_position}
      is_nil(price) -> {:error, :no_price}
      true -> {:ok, run_simulation(scope, holding, quantity, price)}
    end
  end

  defp run_simulation(scope, holding, quantity, price) do
    now = DateTime.utc_now(:second)
    key = {holding.depot_id, holding.isin}

    sell = %Trade{
      depot_id: holding.depot_id,
      isin: holding.isin,
      name: holding.name,
      asset_class: asset_class(holding.type),
      side: "sell",
      quantity: quantity,
      price: price,
      currency: holding.currency,
      fees: Decimal.new(0),
      fx_rate_eur: if(holding.currency == "EUR", do: Decimal.new(1), else: holding.fx_rate_eur),
      executed_at: now
    }

    trades = Trades.list_trades(scope)
    # The position after the simulated sale, so the opening lot is not inflated by it.
    positions =
      Map.update(
        positions(scope),
        key,
        nil,
        &%{&1 | quantity: Decimal.sub(&1.quantity, quantity)}
      )

    settings = settings(scope)
    incomes = incomes(scope)
    %{sales: sales_before} = Fifo.match(trades, positions: positions(scope))
    %{sales: sales_after} = Fifo.match(trades ++ [sell], positions: positions)
    tax_before = year_estimate(now.year, sales_before, settings, incomes).tax.total
    tax_after = year_estimate(now.year, sales_after, settings, incomes).tax.total

    %{
      sale: Enum.find(sales_after, &(&1.trade == sell)),
      tax_before: tax_before,
      tax_after: tax_after,
      extra_tax: Decimal.sub(tax_after, tax_before)
    }
  end

  defp year_estimate(year, sales, settings, incomes) do
    estimate_with_carry(year, sales, settings, years(sales, incomes), incomes)
  end

  # Booked account transactions feed the estimate like the broker timeline.
  # They are recognised during the sync (`Finance.Banking.LedgerImport` and
  # `Finance.Banking.Sync`), so reading the report never writes.
  defp incomes(%Scope{} = scope), do: CapitalIncomes.list_incomes(scope)

  defp asset_class("Aktie"), do: "share"
  defp asset_class(type) when type in @fund_holding_types, do: "fund"
  defp asset_class(_type), do: "other"

  defp estimate_with_carry(year, sales, settings, years, incomes) do
    first = Enum.min([year | years])
    zero = %{share: Decimal.new(0), other: Decimal.new(0)}

    Enum.reduce(first..year//1, {nil, zero}, fn y, {_previous, carry_in} ->
      estimate = Germany.estimate(y, sales, Map.put(settings, :carry_in, carry_in), incomes)
      {estimate, estimate.carry_forward}
    end)
    |> elem(0)
  end

  # Current position and EUR price per unit by `{depot_id, isin}`. The price is
  # the holding's purchase price, converted with today's rate: a rough cost
  # basis, so sales using it are marked estimated by the FIFO matching.
  defp positions(%Scope{} = scope) do
    from(h in Holding,
      join: d in assoc(h, :depot),
      where: d.user_id == ^scope.user.id and not is_nil(h.isin)
    )
    |> Repo.all()
    |> Enum.group_by(&{&1.depot_id, &1.isin})
    |> Map.new(fn {key, [first | _] = holdings} ->
      quantity = holdings |> Enum.map(& &1.quantity) |> Enum.reduce(&Decimal.add/2)
      {key, %{quantity: quantity, price_eur: purchase_price_eur(first)}}
    end)
  end

  defp purchase_price_eur(%Holding{purchase_price: nil}), do: nil
  defp purchase_price_eur(%Holding{currency: "EUR", purchase_price: price}), do: price
  defp purchase_price_eur(%Holding{fx_rate_eur: nil}), do: nil
  defp purchase_price_eur(%Holding{purchase_price: p, fx_rate_eur: r}), do: Decimal.mult(p, r)
end
