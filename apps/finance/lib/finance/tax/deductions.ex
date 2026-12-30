defmodule Finance.Tax.Deductions do
  @moduledoc """
  Deductible expenses for the income tax return, collected from bookings.

  The user maps categories to a tax item (`transaction_groups.tax_item`),
  e.g. "Spenden" to `"donations"`. `year/2` sums the bookings of those
  categories per item and calendar year: expenses count positive, refunds
  reduce the sum. Split parents are skipped (their parts carry the
  categories) and only EUR bookings count. Plain sums, no tax advice: caps,
  the labour share of §35a invoices and the like are for the user to check.
  """
  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.TransactionGroup

  @items [
    {"donations", "Spenden und Mitgliedsbeiträge", "§ 10b EStG"},
    {"household_services", "Haushaltsnahe Dienstleistungen", "§ 35a Abs. 2 EStG"},
    {"craftsmen", "Handwerkerleistungen", "§ 35a Abs. 3 EStG"},
    {"work_equipment", "Arbeitsmittel", "Werbungskosten"},
    {"professional_fees", "Gewerkschafts- und Berufsverbandsbeiträge", "Werbungskosten"}
  ]

  @keys Enum.map(@items, &elem(&1, 0))

  @doc "The tax items as `[%{key, label, reference}]`, in display order."
  def items,
    do: Enum.map(@items, fn {key, label, ref} -> %{key: key, label: label, reference: ref} end)

  @doc "The user's categories with their tax item, sorted by name."
  def categories(%Scope{} = scope) do
    from(g in TransactionGroup, where: g.user_id == ^scope.user.id, order_by: g.name)
    |> Repo.all()
  end

  @doc """
  Sets the tax items from `%{group_id => key}` (`""` clears it). Unknown
  keys are rejected without changing anything.
  """
  def put_items(%Scope{} = scope, mapping) when is_map(mapping) do
    if Enum.all?(Map.values(mapping), &(&1 in ["" | @keys])) do
      Repo.transaction(fn -> Enum.each(mapping, &put_item(scope, &1)) end)
      :ok
    else
      {:error, :unknown_item}
    end
  end

  defp put_item(scope, {id, key}) do
    from(g in TransactionGroup, where: g.user_id == ^scope.user.id and g.id == ^id)
    |> Repo.update_all(set: [tax_item: if(key == "", do: nil, else: key)])
  end

  @doc """
  The deductible items of `year`, each with its categories, total and
  bookings (newest first):

      %{year:, items: [%{key, label, reference, categories, total, bookings}]}

  Only items with at least one mapped category are listed.
  """
  def year(%Scope{} = scope, year) do
    from = Date.new!(year, 1, 1)
    to = Date.new!(year, 12, 31)
    groups = scope |> categories() |> Enum.filter(& &1.tax_item)

    bookings =
      from(t in Transaction,
        join: g in assoc(t, :group),
        where:
          t.user_id == ^scope.user.id and t.splitted != 1 and not is_nil(g.tax_item) and
            t.booking_date >= ^from and t.booking_date <= ^to and
            fragment("coalesce(?, 'EUR')", t.currency) == "EUR",
        order_by: [desc: t.booking_date, desc: t.id],
        select: %{
          id: t.id,
          booking_date: t.booking_date,
          payee: t.payee,
          payer: t.payer,
          purpose: t.purpose,
          amount: t.amount,
          category: g.name,
          tax_item: g.tax_item
        }
      )
      |> Repo.all()
      |> Enum.group_by(& &1.tax_item)

    items =
      for item <- items(),
          item_groups = Enum.filter(groups, &(&1.tax_item == item.key)),
          item_groups != [] do
        rows = Map.get(bookings, item.key, [])

        Map.merge(item, %{
          categories: Enum.map(item_groups, & &1.name),
          total: rows |> Enum.reduce(Decimal.new(0), &Decimal.sub(&2, &1.amount)),
          bookings: rows
        })
      end

    %{year: year, items: items}
  end
end
