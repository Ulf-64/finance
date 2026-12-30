defmodule Finance.Transactions.ImportWriter do
  @moduledoc """
  Shared write path for all transaction importers (CSV, QIF, OFX, MT940, camt,
  MoneyMoney).

  Parsers only produce `{line_number, {:ok, attrs} | {:error, reason}}` rows;
  `write/2` validates them, assigns them to the import account, deduplicates
  against the existing ledger and broadcasts the import.

  `CsvImporter` keeps its own row validation and only reuses the building
  blocks (`bulk_insert/2`, `announce_import/2`).
  """

  import Ecto.Query, only: [from: 2]

  alias Finance.Merchants.Assignments
  alias Finance.Notifications
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions

  @type row :: {pos_integer(), {:ok, map()} | {:error, String.t()}}
  @type result :: %{
          imported: non_neg_integer(),
          skipped: non_neg_integer(),
          errors: [{integer(), String.t()}]
        }

  @spec write([row()], keyword()) :: result()
  def write(rows, opts) do
    user_id = Keyword.fetch!(opts, :user_id)
    account_id = Keyword.get(opts, :account_id)

    {valid, errors} =
      Enum.reduce(rows, {[], []}, fn
        {line, {:error, reason}}, {valid, errors} ->
          {valid, [{line, reason} | errors]}

        {line, {:ok, attrs}}, {valid, errors} ->
          case validate_attrs(attrs) do
            {:ok, attrs} -> {[attrs | valid], errors}
            {:error, reason} -> {valid, [{line, reason} | errors]}
          end
      end)

    valid_attrs =
      valid
      |> Enum.reverse()
      |> Enum.map(&Map.put(&1, :account_id, account_id))

    {imported, skipped} = bulk_insert(valid_attrs, user_id)
    announce_import(user_id, imported)

    %{
      imported: imported,
      skipped: skipped,
      errors: Enum.sort_by(errors, &elem(&1, 0))
    }
  end

  ## Shared parsing helpers

  @doc """
  Parses German and English amounts. Handles `1.234,56`, `1,234.56`,
  `-42,50`, trailing minus and parenthesised negatives.
  """
  def parse_amount(value) do
    trimmed = String.trim(value || "")

    if trimmed == "" do
      {:ok, nil}
    else
      cleaned =
        trimmed
        |> String.replace(~r/[^\d,.\-()]/, "")
        |> normalize_amount_sign()

      if not String.match?(cleaned, ~r/\d/) do
        {:error, "ungültiger Betrag: #{inspect(trimmed)}"}
      else
        result =
          cond do
            String.contains?(cleaned, ",") and String.contains?(cleaned, ".") ->
              split_mixed_amount(cleaned)

            String.contains?(cleaned, ",") ->
              cleaned |> String.replace(".", "") |> String.replace(",", ".") |> Decimal.parse()

            String.contains?(cleaned, ".") ->
              if Regex.match?(~r/^\d{1,3}(\.\d{3})+$/, cleaned) do
                cleaned |> String.replace(".", "") |> Decimal.parse()
              else
                Decimal.parse(cleaned)
              end

            true ->
              Decimal.parse(cleaned)
          end

        case result do
          {%Decimal{} = decimal, ""} -> {:ok, decimal}
          _ -> {:error, "ungültiger Betrag: #{inspect(trimmed)}"}
        end
      end
    end
  end

  def blank_to_nil(nil), do: nil

  def blank_to_nil(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  def stable_hash(parts) do
    parts
    |> Enum.map(&to_string_value/1)
    |> Enum.join("|")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  ## Pipeline

  defp validate_attrs(attrs) do
    changeset = Transaction.changeset(%Transaction{}, attrs)

    if changeset.valid? do
      {:ok, attrs}
    else
      {:error, format_changeset_errors(changeset)}
    end
  end

  @doc """
  Fills in the account's currency when an import row has none
  (SPECIFICATION.md §6.11.1). Amounts without a currency are booked in the
  currency of the account they belong to.
  """
  def put_account_currency(attrs, nil), do: attrs

  def put_account_currency(attrs, account_id) do
    if attrs[:currency] do
      attrs
    else
      case Repo.get(Finance.Account, account_id) do
        nil -> attrs
        account -> Map.put(attrs, :currency, account.currency || "EUR")
      end
    end
  end

  @doc """
  Inserts all rows in one `insert_all`, skipping duplicates via the dedup
  index. Returns `{imported, skipped}`.
  """
  def bulk_insert([], _user_id), do: {0, 0}

  def bulk_insert(attrs_list, user_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    rows =
      Enum.map(attrs_list, &Map.merge(&1, %{user_id: user_id, inserted_at: now, updated_at: now}))

    Repo.transaction(fn ->
      new_rows = reject_known_without_account(rows, user_id)

      {inserted, _} =
        Repo.insert_all(Transaction, new_rows, on_conflict: :nothing)

      {inserted, length(rows) - inserted}
    end)
    |> case do
      {:ok, result} -> result
      {:error, _} -> {0, 0}
    end
  end

  # The unique index on `(account_id, external_id)` cannot catch a re-import
  # into no account: SQLite treats NULL account ids as distinct, and the
  # natural-key index skips rows that carry an `external_id`. Without this
  # check, importing the same camt/MT940/OFX/QIF file twice without choosing
  # an account doubled every booking.
  defp reject_known_without_account(rows, user_id) do
    ids =
      for %{external_id: id} = row <- rows,
          is_binary(id) and is_nil(Map.get(row, :account_id)),
          uniq: true,
          do: id

    known =
      case ids do
        [] ->
          MapSet.new()

        ids ->
          from(t in Transaction,
            where: t.user_id == ^user_id and is_nil(t.account_id) and t.external_id in ^ids,
            select: t.external_id
          )
          |> Repo.all()
          |> MapSet.new()
      end

    Enum.reject(rows, fn row ->
      is_nil(Map.get(row, :account_id)) and MapSet.member?(known, Map.get(row, :external_id))
    end)
  end

  @doc """
  Broadcasts the import and kicks off classification and notification checks
  when at least one row was imported.
  """
  def announce_import(user_id, imported) do
    if imported > 0 do
      Assignments.apply_all(user_id)
      Transactions.broadcast(user_id, {:transactions_imported, imported})
      Transactions.classify_pending_async()
      Notifications.run_checks_async(user_id)
    end
  end

  defp format_changeset_errors(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {field, {msg, _opts}} -> "#{field}: #{msg}" end)
  end

  defp normalize_amount_sign(value) do
    cond do
      String.starts_with?(value, "(") and String.ends_with?(value, ")") ->
        "-" <> String.slice(value, 1, max(String.length(value) - 2, 0))

      String.ends_with?(value, "-") ->
        "-" <> String.trim_trailing(value, "-")

      true ->
        value
    end
  end

  defp split_mixed_amount(value) do
    case Regex.run(~r/^(.*)[.,](\d+)$/, value) do
      [_, integer, decimals] ->
        integer = String.replace(integer, ~r/[.,]/, "")
        Decimal.parse(integer <> "." <> decimals)

      _ ->
        :error
    end
  end

  defp to_string_value(nil), do: ""
  defp to_string_value(%Date{} = date), do: Date.to_iso8601(date)
  defp to_string_value(%Decimal{} = decimal), do: Decimal.to_string(decimal, :normal)
  defp to_string_value(value), do: to_string(value)
end
