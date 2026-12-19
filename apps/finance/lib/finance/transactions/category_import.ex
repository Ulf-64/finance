defmodule Finance.Transactions.CategoryImport do
  @moduledoc """
  Maps category names from an import file onto the user's `TransactionGroup`
  rows, creating the ones that don't exist yet.

  Used by every import path that carries a category (MoneyMoney CSV, MoneyMoney
  plist, Hibiscus CSV). The importer only runs for bookings whose category is
  present in the file; bookings without one still go through the rules.

  MoneyMoney separates nested categories with a backslash
  (`Privatkonten\\Auto`). The leading parts become category groups (see
  `Finance.CategoryGroups`), the last part the category. Category names stay
  unique per user:

    * an existing category in the same group is reused,
    * an existing category outside any group is moved into the group,
    * a name already used in another group becomes `"Group - Name"`.
  """

  import Ecto.Query, warn: false

  alias Finance.CategoryGroups
  alias Finance.Repo
  alias Finance.TransactionGroup

  @doc """
  Resolves the category names in `attrs_list` and returns the list with
  `:group_id` and `:category_source` set. The temporary `:category` key is
  removed so it never reaches `insert_all`.
  """
  @spec apply_categories([map()], integer()) :: [map()]
  def apply_categories(attrs_list, user_id) do
    groups = resolve(user_id, Enum.map(attrs_list, &Map.get(&1, :category)))

    Enum.map(attrs_list, fn attrs ->
      case normalize(Map.get(attrs, :category)) do
        nil ->
          Map.delete(attrs, :category)

        name ->
          attrs
          |> Map.delete(:category)
          |> Map.put(:group_id, Map.fetch!(groups, name))
          |> Map.put(:category_source, "import")
      end
    end)
  end

  @doc """
  Returns `%{normalized_path => category_id}` for the given category paths,
  creating missing groups and categories.
  """
  @spec resolve(integer(), [String.t() | nil]) :: %{String.t() => integer()}
  def resolve(user_id, paths) do
    paths
    |> Enum.map(&normalize/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Map.new(fn path -> {path, resolve_path(user_id, String.split(path, "\\"))} end)
  end

  defp resolve_path(user_id, [name]), do: find_or_create(user_id, name, nil).id

  defp resolve_path(user_id, parts) do
    {group_path, [name]} = Enum.split(parts, -1)
    group = CategoryGroups.ensure_path(user_id, group_path)

    case Repo.get_by(TransactionGroup, user_id: user_id, name: name) do
      nil ->
        find_or_create(user_id, name, group).id

      %TransactionGroup{category_group_id: group_id} = category when group_id == group.id ->
        category.id

      %TransactionGroup{category_group_id: nil} = category ->
        category
        |> Ecto.Changeset.change(category_group_id: group.id)
        |> Repo.update!()
        |> Map.fetch!(:id)

      %TransactionGroup{} ->
        find_or_create(user_id, group.name <> " - " <> name, group).id
    end
  end

  defp find_or_create(user_id, name, group) do
    Repo.get_by(TransactionGroup, user_id: user_id, name: name) ||
      Repo.insert!(%TransactionGroup{
        user_id: user_id,
        name: name,
        category_group_id: group && group.id
      })
  end

  @doc """
  Normalizes a category path: parts are trimmed and whitespace-collapsed,
  empty parts dropped, the backslash separator kept. Returns `nil` for a
  blank path.
  """
  @spec normalize(String.t() | nil) :: String.t() | nil
  def normalize(nil), do: nil

  def normalize(path) when is_binary(path) do
    parts =
      path
      |> String.split("\\")
      |> Enum.map(&(&1 |> String.replace(~r/\s+/, " ") |> String.trim()))
      |> Enum.reject(&(&1 == ""))

    if parts == [], do: nil, else: Enum.join(parts, "\\")
  end
end
