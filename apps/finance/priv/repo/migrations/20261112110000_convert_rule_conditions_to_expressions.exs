defmodule Finance.Repo.Migrations.ConvertRuleConditionsToExpressions do
  use Ecto.Migration

  @moduledoc """
  Replaces the structured rule conditions (`conditions` + `match`) with a rule
  expression in MoneyMoney syntax (`expression`).

  The conversion keeps each rule's semantics:

    * `contains` becomes a `*value*` word wildcard — for values made of
      letters and digits this is exactly the old substring match. Values with
      wildcard or backslash characters fall back to a regex.
    * `equals` / `starts_with` become anchored, case-insensitive regexes, so
      `starts_with STAR` does not suddenly match "Kino Star".
    * `amount` `lt`/`gt`/`between` become `amount<…`, `amount>…` and
      `(amount>=… AND amount<=…)`.
    * `match: "any"` joins the parts with `OR`, otherwise with `AND`.

  The conversion is self-contained on purpose so the migration does not depend
  on application modules that may change later.
  """

  @prefixes %{
    "any_text" => "",
    "payee" => "payee:",
    "payer" => "payer:",
    "purpose" => "purpose:",
    "iban" => "remote_account:",
    "transaction_type" => "booking_text:"
  }

  def up do
    alter table(:rules) do
      add :expression, :text
    end

    flush()

    %{rows: rows} = repo().query!("SELECT id, conditions, match FROM rules")

    for [id, conditions, match] <- rows do
      expression = conditions |> decode() |> to_expression(match)
      repo().query!("UPDATE rules SET expression = ? WHERE id = ?", [expression, id])
    end

    alter table(:rules) do
      remove :conditions
      remove :match
    end
  end

  def down do
    raise Ecto.MigrationError,
          "rule expressions cannot be converted back into structured conditions"
  end

  defp decode(json) when is_binary(json), do: Jason.decode!(json)
  defp decode(list) when is_list(list), do: list

  defp to_expression(conditions, match) do
    joiner = if match == "any", do: " OR ", else: " AND "
    Enum.map_join(conditions, joiner, &condition/1)
  end

  defp condition(%{"field" => "amount", "operator" => "between"} = c) do
    [low, high] = Enum.sort_by([number(c["value"]), number(c["value2"])], & &1, Decimal)
    "(amount>=#{Decimal.to_string(low, :normal)} AND amount<=#{Decimal.to_string(high, :normal)})"
  end

  defp condition(%{"field" => "amount", "operator" => op, "value" => value}) do
    symbol = if op == "lt", do: "<", else: ">"
    "amount" <> symbol <> Decimal.to_string(number(value), :normal)
  end

  defp condition(%{"field" => field, "operator" => op, "value" => value}) do
    prefix = Map.fetch!(@prefixes, field)

    case op do
      "contains" -> prefix <> contains(value)
      "equals" -> prefix <> regex("^" <> escape(value) <> "$")
      "starts_with" -> prefix <> regex("^" <> escape(value))
    end
  end

  defp contains(value) do
    if String.contains?(value, ["*", "?", "\\"]) do
      regex(escape(value))
    else
      quote_if_needed("*" <> value <> "*")
    end
  end

  defp quote_if_needed(word) do
    if Regex.match?(~r/[\s()"]/u, word) or String.starts_with?(word, "/") do
      ~s(") <> String.replace(word, ~s("), ~s(\\")) <> ~s(")
    else
      word
    end
  end

  defp regex(source), do: "/" <> source <> "/"

  defp escape(value), do: value |> Regex.escape() |> String.replace("/", "\\/")

  defp number(value) do
    {decimal, ""} = value |> to_string() |> String.trim() |> Decimal.parse()
    decimal
  end
end
