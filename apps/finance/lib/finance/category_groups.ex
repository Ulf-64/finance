defmodule Finance.CategoryGroups do
  @moduledoc """
  Category groups: a per-user tree of groups that contains the categories
  (`Finance.TransactionGroup`), modelled on MoneyMoney.

  Groups nest arbitrarily via `parent_id`. Deleting a group moves its
  subgroups and categories one level up, so no category is lost.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.CategoryGroup
  alias Finance.Repo
  alias Finance.TransactionGroup

  @separator " › "
  @fallback_name "Sonstiges"

  @type tree_node :: %{
          group: CategoryGroup.t(),
          children: [tree_node],
          categories: [TransactionGroup.t()]
        }

  ## CRUD

  def list(%Scope{} = scope) do
    CategoryGroup
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> Repo.all()
  end

  def get!(%Scope{} = scope, id), do: Repo.get_by!(CategoryGroup, id: id, user_id: scope.user.id)

  def change(%CategoryGroup{} = group, attrs \\ %{}), do: CategoryGroup.changeset(group, attrs)

  def create(%Scope{} = scope, attrs) do
    %CategoryGroup{user_id: scope.user.id}
    |> CategoryGroup.changeset(attrs)
    |> validate_parent(scope, nil)
    |> Repo.insert()
  end

  def update(%Scope{} = scope, %CategoryGroup{} = group, attrs) do
    group
    |> CategoryGroup.changeset(attrs)
    |> validate_parent(scope, group)
    |> Repo.update()
  end

  @doc """
  Deletes `group`; its subgroups and categories move to the group's parent.
  Returns `{:error, :name_conflict}` when a subgroup would collide with an
  equally named group on the level above.
  """
  def delete(%Scope{} = scope, %CategoryGroup{user_id: user_id} = group)
      when user_id == scope.user.id do
    groups = list(scope)
    child_names = for g <- groups, g.parent_id == group.id, do: g.name

    sibling_names =
      for g <- groups, g.parent_id == group.parent_id and g.id != group.id, do: g.name

    if Enum.any?(child_names, &(&1 in sibling_names)) do
      {:error, :name_conflict}
    else
      Repo.transaction(fn ->
        from(g in CategoryGroup, where: g.parent_id == ^group.id)
        |> Repo.update_all(set: [parent_id: group.parent_id])

        from(c in TransactionGroup, where: c.category_group_id == ^group.id)
        |> Repo.update_all(set: [category_group_id: group.parent_id])

        Repo.delete!(group)
      end)
    end
  end

  # The parent must belong to the user and must not be the group itself or
  # one of its descendants (that would detach a cycle from the tree).
  defp validate_parent(changeset, scope, group) do
    Ecto.Changeset.validate_change(changeset, :parent_id, fn :parent_id, parent_id ->
      groups = list(scope)

      cond do
        not Enum.any?(groups, &(&1.id == parent_id)) ->
          [parent_id: "ist keine eigene Gruppe"]

        group && parent_id in [group.id | descendant_ids(groups, group.id)] ->
          [parent_id: "darf nicht die Gruppe selbst oder eine Untergruppe sein"]

        true ->
          []
      end
    end)
  end

  defp descendant_ids(groups, id) do
    children = for g <- groups, g.parent_id == id, do: g.id
    children ++ Enum.flat_map(children, &descendant_ids(groups, &1))
  end

  ## Tree

  @doc """
  Returns the user's groups as a tree plus the categories outside any group:
  `%{groups: [tree_node], categories: [category]}`. Everything is sorted by
  name.
  """
  @spec tree(Scope.t()) :: %{groups: [tree_node], categories: [TransactionGroup.t()]}
  def tree(%Scope{} = scope) do
    groups = list(scope)

    categories =
      TransactionGroup
      |> where(user_id: ^scope.user.id)
      |> order_by(asc: :name)
      |> Repo.all()

    by_group = Enum.group_by(categories, & &1.category_group_id)

    %{
      groups: build(groups, by_group, nil),
      categories: Map.get(by_group, nil, [])
    }
  end

  defp build(groups, by_group, parent_id) do
    for group <- groups, group.parent_id == parent_id do
      %{
        group: group,
        children: build(groups, by_group, group.id),
        categories: Map.get(by_group, group.id, [])
      }
    end
  end

  @doc """
  `{label, id}` pairs for category selects. Labels carry the group path
  (`"Privat › Auto › Versicherung"`), sorted by label.
  """
  def category_options(%Scope{} = scope) do
    %{groups: groups, categories: categories} = tree(scope)

    (Enum.map(categories, &{&1.name, &1.id}) ++ Enum.flat_map(groups, &node_options(&1, [])))
    |> Enum.sort_by(fn {label, _id} -> String.downcase(label) end)
  end

  defp node_options(%{group: group, children: children, categories: categories}, path) do
    path = path ++ [group.name]
    prefix = Enum.join(path, @separator) <> @separator

    Enum.map(categories, &{prefix <> &1.name, &1.id}) ++
      Enum.flat_map(children, &node_options(&1, path))
  end

  @doc """
  `{label, id}` pairs for group selects, labelled with their full path.
  Groups in `exclude` and their descendants are left out (used when moving a
  group, which must not land inside itself).
  """
  def group_options(%Scope{} = scope, exclude \\ nil) do
    %{groups: groups} = tree(scope)

    groups
    |> Enum.flat_map(&group_node_options(&1, [], exclude))
    |> Enum.sort_by(fn {label, _id} -> String.downcase(label) end)
  end

  defp group_node_options(%{group: %{id: id}}, _path, id), do: []

  defp group_node_options(%{group: group, children: children}, path, exclude) do
    path = path ++ [group.name]

    [
      {Enum.join(path, @separator), group.id}
      | Enum.flat_map(children, &group_node_options(&1, path, exclude))
    ]
  end

  @doc """
  Finds or creates the chain of groups named by `path` (outermost first) and
  returns the innermost group, or `nil` for an empty path. Used by imports.
  """
  def ensure_path(_user_id, []), do: nil

  def ensure_path(user_id, path) when is_list(path) do
    Enum.reduce(path, nil, fn name, parent ->
      parent_id = parent && parent.id

      query =
        from(g in CategoryGroup, where: g.user_id == ^user_id and g.name == ^name)

      query =
        if parent_id,
          do: where(query, [g], g.parent_id == ^parent_id),
          else: where(query, [g], is_nil(g.parent_id))

      Repo.one(query) ||
        Repo.insert!(%CategoryGroup{user_id: user_id, name: name, parent_id: parent_id})
    end)
  end

  ## Totals

  @doc """
  Flattens `tree` into display rows with amounts rolled up into the groups.

  `amounts` maps category ids to `Decimal`s; the key `nil` holds bookings
  without a category and is shown as "Sonstiges" (merged into a category of
  that name when one exists). Branches without any amount are dropped.
  Siblings are ordered by total, descending.

  Each row is `%{kind: :group | :category, id, name, depth, total}`.
  """
  def rows_with_totals(%{groups: groups, categories: categories}, amounts) do
    {amounts, pseudo} = fold_uncategorized(groups, categories, amounts)

    roots =
      Enum.map(groups, &group_entry(&1, amounts, 0)) ++
        Enum.map(categories, &category_entry(&1, amounts, 0)) ++ pseudo

    roots
    |> Enum.reject(&zero?(&1.total))
    |> Enum.sort_by(& &1.total, {:desc, Decimal})
    |> Enum.flat_map(&flatten/1)
  end

  defp group_entry(%{group: group, children: children, categories: categories}, amounts, depth) do
    entries =
      (Enum.map(children, &group_entry(&1, amounts, depth + 1)) ++
         Enum.map(categories, &category_entry(&1, amounts, depth + 1)))
      |> Enum.reject(&zero?(&1.total))
      |> Enum.sort_by(& &1.total, {:desc, Decimal})

    %{
      kind: :group,
      id: group.id,
      name: group.name,
      depth: depth,
      total: Enum.reduce(entries, Decimal.new(0), &Decimal.add(&1.total, &2)),
      entries: entries
    }
  end

  defp category_entry(category, amounts, depth) do
    %{
      kind: :category,
      id: category.id,
      name: category.name,
      depth: depth,
      total: Map.get(amounts, category.id, Decimal.new(0)),
      entries: []
    }
  end

  defp flatten(%{entries: entries} = entry),
    do: [Map.delete(entry, :entries) | Enum.flat_map(entries, &flatten/1)]

  # Uncategorized bookings (`nil` key) belong to "Sonstiges": merged into the
  # real category of that name if there is one, otherwise a root pseudo row.
  defp fold_uncategorized(groups, categories, amounts) do
    case Map.pop(amounts, nil) do
      {nil, amounts} ->
        {amounts, []}

      {total, amounts} ->
        case find_category(groups, categories, @fallback_name) do
          %TransactionGroup{id: id} ->
            {Map.update(amounts, id, total, &Decimal.add(&1, total)), []}

          nil ->
            pseudo = %{
              kind: :category,
              id: nil,
              name: @fallback_name,
              depth: 0,
              total: total,
              entries: []
            }

            {amounts, [pseudo]}
        end
    end
  end

  defp find_category(groups, categories, name) do
    Enum.find(categories, &(&1.name == name)) ||
      Enum.find_value(groups, fn node ->
        find_category(node.children, node.categories, name)
      end)
  end

  @doc """
  Arranges `budgets` (as returned by
  `Finance.Transactions.budgets_with_current_spend/2`) along `tree`: each
  group with budgeted categories below it gets a row summing them. Siblings
  are ordered by progress, most stretched first.

  A group row only carries totals when every budget below it uses the same
  interval — a monthly and a yearly limit have no meaningful sum. Its
  `budget_amount`, `current_spend` and `budget_interval` are `nil` then.

  Each row is `%{kind, id, name, depth, budget_amount, budget_interval,
  current_spend, progress_pct}`; category rows also carry the original
  `:budget`.
  """
  def budget_rows(%{groups: groups, categories: categories}, budgets) do
    by_category = Map.new(budgets, &{&1.group.id, &1})

    (Enum.map(groups, &budget_group_entry(&1, by_category, 0)) ++
       budget_category_entries(categories, by_category, 0))
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(& &1.progress_pct, :desc)
    |> Enum.flat_map(&flatten/1)
  end

  defp budget_group_entry(%{group: group} = node, by_category, depth) do
    entries =
      (Enum.map(node.children, &budget_group_entry(&1, by_category, depth + 1)) ++
         budget_category_entries(node.categories, by_category, depth + 1))
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(& &1.progress_pct, :desc)

    if entries == [] do
      nil
    else
      amounts = Enum.map(entries, & &1.budget_amount)
      intervals = entries |> Enum.map(& &1.budget_interval) |> Enum.uniq()

      if Enum.any?(amounts, &is_nil/1) or length(intervals) > 1 do
        %{
          kind: :group,
          id: group.id,
          name: group.name,
          depth: depth,
          budget_amount: nil,
          budget_interval: nil,
          current_spend: nil,
          progress_pct: 0.0,
          entries: entries
        }
      else
        amount = Enum.reduce(amounts, &Decimal.add/2)
        spend = entries |> Enum.map(& &1.current_spend) |> Enum.reduce(&Decimal.add/2)

        %{
          kind: :group,
          id: group.id,
          name: group.name,
          depth: depth,
          budget_amount: amount,
          budget_interval: hd(intervals),
          current_spend: spend,
          progress_pct: progress(spend, amount),
          entries: entries
        }
      end
    end
  end

  defp budget_category_entries(categories, by_category, depth) do
    for category <- categories, budget = Map.get(by_category, category.id) do
      %{
        kind: :category,
        id: category.id,
        name: category.name,
        depth: depth,
        budget_amount: budget.budget_amount,
        budget_interval: budget.budget_interval,
        current_spend: budget.current_spend,
        progress_pct: budget.progress_pct,
        budget: budget,
        entries: []
      }
    end
  end

  defp progress(spend, limit) do
    if Decimal.equal?(limit, 0),
      do: 0.0,
      else: spend |> Decimal.div(limit) |> Decimal.mult(100) |> Decimal.to_float()
  end

  defp zero?(decimal), do: Decimal.equal?(decimal, 0)
end
