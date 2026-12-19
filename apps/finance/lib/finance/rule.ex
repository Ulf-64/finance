defmodule Finance.Rule do
  @moduledoc """
  A deterministic categorization rule. When its `expression` matches a
  transaction, the rule assigns its `group` and adds its `tags`.

  The expression uses the MoneyMoney rule syntax — see
  `Finance.Rule.Expression`.

  Rules run *before* the income hard-rule and the "Sonstiges" fallback (see
  `Finance.Transactions.reclassify/1`); the first active rule (ordered by
  `position`) whose expression matches wins.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Rule.Expression
  alias Finance.TransactionGroup

  schema "rules" do
    field :name, :string
    field :expression, :string
    field :tags, {:array, :string}, default: []
    field :position, :integer, default: 0
    field :active, :boolean, default: true

    # Parsed `expression`, set by `compile/1` so bulk matching parses once.
    field :compiled, :any, virtual: true

    belongs_to :user, Finance.Accounts.User
    belongs_to :group, TransactionGroup

    timestamps()
  end

  def changeset(rule, attrs) do
    rule
    |> cast(pre_normalize_tags(attrs), [:name, :expression, :group_id, :tags, :position, :active])
    |> update_change(:expression, &String.trim/1)
    |> validate_required([:name, :group_id, :expression])
    |> validate_expression()
    |> foreign_key_constraint(:group_id)
  end

  defp validate_expression(changeset) do
    validate_change(changeset, :expression, fn :expression, source ->
      case Expression.parse(source) do
        {:ok, _ast} -> []
        {:error, message} -> [expression: message]
      end
    end)
  end

  @doc """
  Parses the rule's expression once and keeps the result in `:compiled`.
  """
  def compile(%__MODULE__{expression: source} = rule) do
    {:ok, ast} = Expression.parse(source)
    %{rule | compiled: ast}
  end

  @doc """
  Returns `true` when the rule's expression matches `transaction`. Uses the
  compiled expression when present. `local_account:` needs the transaction's
  `:account` preloaded.
  """
  def matches?(%__MODULE__{compiled: nil} = rule, transaction),
    do: rule |> compile() |> matches?(transaction)

  def matches?(%__MODULE__{compiled: ast}, transaction), do: Expression.matches?(ast, transaction)

  # Tags arrive as a comma-separated string OR an array — same forgiving
  # normalization as `Finance.Transaction`: trimmed, deduped, empties dropped.
  defp pre_normalize_tags(attrs) do
    cond do
      Map.has_key?(attrs, "tags") -> Map.put(attrs, "tags", normalize_tag_value(attrs["tags"]))
      Map.has_key?(attrs, :tags) -> Map.put(attrs, :tags, normalize_tag_value(attrs[:tags]))
      true -> attrs
    end
  end

  defp normalize_tag_value(nil), do: []

  defp normalize_tag_value(tags) when is_binary(tags) do
    tags |> String.split(",") |> normalize_tag_value()
  end

  defp normalize_tag_value(tags) when is_list(tags) do
    tags
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end
end
