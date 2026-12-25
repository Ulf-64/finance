defmodule Finance.AccountGroups do
  @moduledoc """
  Account groups: a per-user tree of groups that contains the accounts
  (`Finance.Account`), modelled on MoneyMoney.

  Groups nest arbitrarily via `parent_id`. Deleting a group moves its
  subgroups and accounts one level up, so no account is lost.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.AccountGroup
  alias Finance.Accounts.Scope
  alias Finance.Repo

  @separator " › "

  @type tree_node :: %{group: AccountGroup.t(), children: [tree_node], accounts: [Account.t()]}

  ## CRUD

  def list(%Scope{} = scope) do
    AccountGroup
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :sort, asc: :name)
    |> Repo.all()
  end

  def get!(%Scope{} = scope, id), do: Repo.get_by!(AccountGroup, id: id, user_id: scope.user.id)

  def change(%AccountGroup{} = group, attrs \\ %{}), do: AccountGroup.changeset(group, attrs)

  def create(%Scope{} = scope, attrs) do
    %AccountGroup{user_id: scope.user.id}
    |> AccountGroup.changeset(attrs)
    |> validate_parent(scope, nil)
    |> Repo.insert()
  end

  def update(%Scope{} = scope, %AccountGroup{} = group, attrs) do
    group
    |> AccountGroup.changeset(attrs)
    |> validate_parent(scope, group)
    |> Repo.update()
  end

  @doc """
  Deletes `group`; its subgroups and accounts move to the group's parent.
  Returns `{:error, :name_conflict}` when a subgroup would collide with an
  equally named group on the level above.
  """
  def delete(%Scope{} = scope, %AccountGroup{user_id: user_id} = group)
      when user_id == scope.user.id do
    groups = list(scope)
    child_names = for g <- groups, g.parent_id == group.id, do: g.name

    sibling_names =
      for g <- groups, g.parent_id == group.parent_id and g.id != group.id, do: g.name

    if Enum.any?(child_names, &(&1 in sibling_names)) do
      {:error, :name_conflict}
    else
      Repo.transaction(fn ->
        from(g in AccountGroup, where: g.parent_id == ^group.id)
        |> Repo.update_all(set: [parent_id: group.parent_id])

        from(a in Account, where: a.account_group_id == ^group.id)
        |> Repo.update_all(set: [account_group_id: group.parent_id])

        Repo.delete!(group)
      end)
    end
  end

  @doc """
  Validates that `:account_group_id` in `changeset` names a group of `user_id`.
  """
  def validate_own_group(changeset, user_id) do
    Ecto.Changeset.validate_change(changeset, :account_group_id, fn _, group_id ->
      if Repo.exists?(
           from(g in AccountGroup, where: g.id == ^group_id and g.user_id == ^user_id)
         ),
         do: [],
         else: [account_group_id: "ist keine eigene Gruppe"]
    end)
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
  Arranges `accounts` (e.g. from `Finance.Accounts.list_accounts/1`) along the
  user's groups: `%{groups: [tree_node], accounts: [account]}`, the latter
  being the accounts outside any group. Groups are sorted by manual `sort`,
  then name; accounts keep their given order.
  """
  @spec tree(Scope.t(), [Account.t()]) :: %{groups: [tree_node], accounts: [Account.t()]}
  def tree(%Scope{} = scope, accounts) do
    by_group = Enum.group_by(accounts, & &1.account_group_id)

    %{groups: build(list(scope), by_group, nil), accounts: Map.get(by_group, nil, [])}
  end

  defp build(groups, by_group, parent_id) do
    for group <- groups, group.parent_id == parent_id do
      %{
        group: group,
        children: build(groups, by_group, group.id),
        accounts: Map.get(by_group, group.id, [])
      }
    end
  end

  @doc """
  Flattens a `tree/2` into display rows: each group (with the summed current
  balance of every account below it) followed by its subgroups and accounts,
  ungrouped accounts at the end. Collapsed groups keep their own row only.
  Used by /accounts and the dashboard, which share the collapse state.
  """
  def rows(%{groups: groups, accounts: accounts}) do
    Enum.flat_map(groups, &group_rows(&1, 0)) ++
      Enum.map(accounts, &account_row(&1, 0))
  end

  defp group_rows(%{group: group, children: children, accounts: accounts} = node, depth) do
    open? = group.expanded

    rows = [
      %{
        kind: :group,
        group: group,
        depth: depth,
        totals: balance_totals(node),
        collapsed: not open?
      }
    ]

    rows =
      if open? do
        rows ++
          Enum.flat_map(children, &group_rows(&1, depth + 1)) ++
          Enum.map(accounts, &account_row(&1, depth + 1))
      else
        rows
      end

    rows
  end

  defp account_row(account, depth), do: %{kind: :account, account: account, depth: depth}

  # Group totals are per currency (SPECIFICATION.md §6.11.1); the account's
  # own currency comes first, others follow alphabetically.
  defp balance_totals(%{children: children, accounts: accounts}) do
    accounts
    |> Enum.reject(& &1.closed)
    |> Kernel.++(Enum.flat_map(children, &tree_accounts/1))
    |> balance_sums()
  end

  defp tree_accounts(%{children: children, accounts: accounts}) do
    accounts ++ Enum.flat_map(children, &tree_accounts/1)
  end

  @doc "Sums the current balances of the open `accounts` per currency, EUR first."
  def balance_sums(accounts) do
    accounts
    |> Enum.reject(& &1.closed)
    |> Enum.flat_map(& &1.balances)
    |> Enum.reduce(%{}, fn {currency, amount}, acc ->
      Map.update(acc, currency, amount, &Decimal.add(&1, amount))
    end)
    |> Enum.sort_by(fn {currency, _} -> {currency != "EUR", currency} end)
  end

  @doc """
  Ids of the user's accounts in group `group_id` or any of its subgroups.
  """
  @spec account_ids(Scope.t(), integer()) :: [integer()]
  def account_ids(%Scope{} = scope, group_id) do
    group_ids = [group_id | descendant_ids(list(scope), group_id)]

    Account
    |> where([a], a.user_id == ^scope.user.id and a.account_group_id in ^group_ids)
    |> select([a], a.id)
    |> Repo.all()
  end

  @doc """
  `{label, id}` pairs for group selects, labelled with their full path
  (`"Privat › Banken"`). Groups in `exclude` and their descendants are left out
  (used when moving a group, which must not land inside itself).
  """
  def group_options(%Scope{} = scope, exclude \\ nil) do
    %{groups: groups} = tree(scope, [])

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

      query = from(g in AccountGroup, where: g.user_id == ^user_id and g.name == ^name)

      query =
        if parent_id,
          do: where(query, [g], g.parent_id == ^parent_id),
          else: where(query, [g], is_nil(g.parent_id))

      Repo.one(query) ||
        Repo.insert!(%AccountGroup{user_id: user_id, name: name, parent_id: parent_id})
    end)
  end
end
