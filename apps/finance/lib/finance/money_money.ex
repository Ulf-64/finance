defmodule Finance.MoneyMoney do
  @moduledoc """
  Imports MoneyMoney's XML property-list exports.

  MoneyMoney exposes four data exports over AppleScript, each returning a plist:

    * `export transactions … as "plist"` — `%{"transactions" => [entry]}`
    * `export accounts`                  — `[account]`
    * `export portfolio … as "plist"`    — `%{"securities" => [security]}`
    * `export categories`                — `[category]`

  The plist export carries the fields the built-in CSV drops: the stable
  transaction id, `booked`, `comment`, the SEPA references, the transaction
  code and the category. Those land in the regular columns and, for anything
  without a column of its own, in `raw`.

  Categories are mapped onto `TransactionGroup` rows (see
  `Finance.Transactions.CategoryImport`). Budgets are imported from the
  category export; categories without a budget are only created when a
  booking references them.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.AccountGroups
  alias Finance.Depot
  alias Finance.Holding
  alias Finance.Plist
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.Transactions.CategoryImport
  alias Finance.Transactions.ImportWriter

  @type result :: %{
          imported: non_neg_integer(),
          skipped: non_neg_integer(),
          errors: [{integer(), String.t()}],
          format: atom()
        }

  @doc """
  Imports a MoneyMoney plist. The export kind is detected from the plist
  itself, so the same upload button accepts transactions, accounts, portfolio
  and categories.

  Options:

    * `:user_id` — required owner
    * `:account_id` — target account for transaction exports that do not name
      the owning account (MoneyMoney's transaction export does not include it)
  """
  @spec import(binary(), keyword()) :: result()
  def import(binary, opts) do
    with {:ok, plist} <- Plist.decode(binary) do
      case kind(plist) do
        :transactions -> import_transactions(plist, opts)
        :accounts -> import_accounts(plist, opts)
        :portfolio -> import_portfolio(plist, opts)
        :categories -> import_categories(plist, opts)
        :unknown -> unknown_format()
      end
    else
      {:error, :invalid_plist} ->
        %{
          imported: 0,
          skipped: 0,
          errors: [{1, "keine gültige XML-Property-List"}],
          format: :unknown
        }
    end
  end

  @doc "Returns true when `binary` looks like an XML property list."
  @spec plist?(binary()) :: boolean()
  def plist?(binary) when is_binary(binary) do
    String.contains?(binary, "<plist") and String.contains?(binary, "<?xml")
  end

  @doc "Returns the export kind of an already decoded plist."
  @spec kind(term()) :: :transactions | :accounts | :portfolio | :categories | :unknown
  def kind(%{"transactions" => entries}) when is_list(entries), do: :transactions
  def kind(%{"securities" => entries}) when is_list(entries), do: :portfolio
  def kind(%{"categories" => entries}) when is_list(entries), do: :categories

  # `export accounts` and `export categories` both return a bare array. The
  # first entry's fields tell them apart.
  def kind([first | _]) when is_map(first) do
    cond do
      Map.has_key?(first, "accountNumber") or Map.has_key?(first, "balance") -> :accounts
      Map.has_key?(first, "budget") or Map.has_key?(first, "indentation") -> :categories
      true -> :unknown
    end
  end

  def kind(_), do: :unknown

  ## Transactions

  defp import_transactions(%{"transactions" => entries}, opts) do
    user_id = Keyword.fetch!(opts, :user_id)
    groups = CategoryImport.resolve(user_id, Enum.map(entries, &category/1))

    rows =
      entries
      |> Enum.with_index(2)
      |> Enum.map(fn {entry, line} ->
        case transaction_attrs(entry) do
          {:ok, attrs} -> {line, {:ok, put_category(attrs, groups)}}
          {:error, reason} -> {line, {:error, reason}}
        end
      end)

    {rows, duplicates} = drop_already_imported(rows, user_id)
    result = ImportWriter.write(rows, opts)
    Map.merge(result, %{skipped: result.skipped + duplicates, format: :moneymoney})
  end

  defp transaction_attrs(entry) when is_map(entry) do
    with {:ok, booking_date} when not is_nil(booking_date) <- date(entry["bookingDate"]),
         {:ok, value_date} <- date(entry["valueDate"] || entry["bookingDate"]),
         {:ok, amount} <- decimal(entry["amount"]) do
      name = blank_to_nil(entry["name"])
      {payer, payee} = counterparty(amount, name)

      {:ok,
       %{
         booking_date: booking_date,
         value_date: value_date,
         status: status(entry["booked"]),
         payer: payer,
         payee: payee,
         purpose: blank_to_nil(entry["purpose"]),
         transaction_type: blank_to_nil(entry["bookingText"]),
         iban: blank_to_nil(entry["accountNumber"]),
         amount: amount,
         currency: blank_to_nil(entry["currency"]),
         creditor_id: blank_to_nil(entry["creditorId"]),
         mandate_reference: blank_to_nil(entry["mandateReference"]),
         end_to_end_reference: blank_to_nil(entry["endToEndReference"]),
         purpose_code: blank_to_nil(entry["purposeCode"]),
         notes: blank_to_nil(entry["comment"]),
         checked: entry["checkmark"] == true,
         external_id: external_id(entry["id"]),
         category: blank_to_nil(entry["category"]),
         raw: entry
       }}
    else
      {:ok, nil} -> {:error, "Buchungsdatum fehlt"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp transaction_attrs(_), do: {:error, "Umsatz ist kein Objekt"}

  defp counterparty(%Decimal{} = amount, name) do
    if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}
  end

  defp status(true), do: "BOOK"
  defp status(false), do: "PDNG"
  defp status(_), do: nil

  # The plist id is stable across exports, so a re-import of the same range is
  # recognised without depending on the natural dedup key. The prefix keeps it
  # apart from provider ids (Enable Banking uses UUIDs) on the same account.
  defp external_id(nil), do: nil
  defp external_id(id), do: "moneymoney:#{id}"

  defp put_category(attrs, groups) do
    case CategoryImport.normalize(attrs[:category]) do
      nil ->
        Map.delete(attrs, :category)

      name ->
        attrs
        |> Map.delete(:category)
        |> Map.put(:group_id, Map.fetch!(groups, name))
        |> Map.put(:category_source, "import")
    end
  end

  defp category(entry) when is_map(entry), do: blank_to_nil(entry["category"])
  defp category(_), do: nil

  # A re-import would collide with the unique `(account_id, external_id)` index,
  # which is not the conflict target of the shared bulk insert. Drop those rows
  # up front instead of letting them abort the whole insert.
  defp drop_already_imported(rows, user_id) do
    valid =
      for {_line, {:ok, %{external_id: id}}} when is_binary(id) <- rows, do: id

    existing =
      case valid do
        [] ->
          MapSet.new()

        ids ->
          from(t in Transaction,
            where: t.user_id == ^user_id and t.external_id in ^ids,
            select: t.external_id
          )
          |> Repo.all()
          |> MapSet.new()
      end

    rows =
      Enum.reject(rows, fn
        {_line, {:ok, %{external_id: id}}} when is_binary(id) -> MapSet.member?(existing, id)
        _ -> false
      end)

    {rows, length(valid) - length(for {_line, {:ok, _}} <- rows, do: :ok)}
  end

  ## Accounts

  defp import_accounts(accounts, opts) do
    user_id = Keyword.fetch!(opts, :user_id)

    # Same tree encoding as the category export: a flat list in tree order,
    # `indentation` gives the depth, `stack` holds the enclosing groups.
    {imported, errors, _stack} =
      accounts
      |> Enum.with_index(1)
      |> Enum.reduce({0, [], []}, fn {account, line}, {count, errors, stack} ->
        stack = enclosing(stack, account)

        case import_account(account, Enum.map(stack, &elem(&1, 1)), user_id) do
          {:group, name} -> {count, errors, stack ++ [{indentation(account), name}]}
          :skip -> {count, errors, stack}
          {:ok, _account} -> {count + 1, errors, stack}
          {:error, reason} -> {count, [{line, reason} | errors], stack}
        end
      end)

    %{imported: imported, skipped: 0, errors: Enum.reverse(errors), format: :moneymoney_accounts}
  end

  # Account groups only feed the path of the accounts below them; they are
  # created once an account lands in them. Portfolio accounts hold securities,
  # not cash — importing them as a cash account would distort the total wealth.
  defp import_account(%{"group" => true} = group, _path, _user_id) do
    case blank_to_nil(group["name"]) do
      nil -> :skip
      name -> {:group, String.trim(name)}
    end
  end

  defp import_account(%{"portfolio" => true}, _path, _user_id), do: :skip

  defp import_account(account, path, user_id) when is_map(account) do
    name = blank_to_nil(account["name"])
    external_id = external_id(account["uuid"])
    iban = blank_to_nil(account["iban"])

    attrs = %{
      name: name,
      iban: iban,
      bank: blank_to_nil(account["bic"]) || blank_to_nil(account["bankCode"]),
      balance: balance(account["balance"]),
      balance_date: date_or_nil(account["balanceDate"]),
      currency: blank_to_nil(account["currency"]) || "EUR",
      type: blank_to_nil(account["type"]),
      external_id: external_id
    }

    if is_nil(name) do
      {:error, "Konto ohne Namen"}
    else
      changeset =
        case find_account(user_id, iban, external_id) do
          nil -> Account.banking_changeset(%Account{user_id: user_id}, attrs)
          account -> Account.banking_changeset(account, attrs)
        end

      changeset = put_account_group(changeset, user_id, path)

      case Repo.insert_or_update(changeset) do
        {:ok, account} -> {:ok, account}
        {:error, changeset} -> {:error, format_changeset(changeset)}
      end
    end
  end

  defp import_account(_account, _path, _user_id), do: {:error, "Konto ist kein Objekt"}

  # An account at the top level of MoneyMoney keeps a group assigned locally.
  defp put_account_group(changeset, _user_id, []), do: changeset

  defp put_account_group(changeset, user_id, path) do
    group = AccountGroups.ensure_path(user_id, path)
    Ecto.Changeset.put_change(changeset, :account_group_id, group.id)
  end

  defp find_account(user_id, iban, external_id) do
    query =
      if is_nil(iban) do
        from(a in Account, where: a.user_id == ^user_id and a.external_id == ^external_id)
      else
        from(a in Account,
          where: a.user_id == ^user_id and (a.iban == ^iban or a.external_id == ^external_id)
        )
      end

    query |> limit(1) |> Repo.one()
  end

  # MoneyMoney writes the balance as an array holding one [amount, currency]
  # pair; a flat [amount, currency] is accepted as well.
  defp balance([[amount, _currency] | _]) do
    case decimal(amount) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  defp balance([amount, _currency]) do
    case decimal(amount) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  defp balance(_), do: nil

  ## Portfolio

  defp import_portfolio(%{"securities" => securities}, opts) do
    user_id = Keyword.fetch!(opts, :user_id)

    {imported, errors} =
      securities
      |> Enum.with_index(1)
      |> Enum.reduce({0, []}, fn {security, line}, {count, errors} ->
        case import_security(security, user_id) do
          {:ok, _holding} -> {count + 1, errors}
          {:error, reason} -> {count, [{line, reason} | errors]}
        end
      end)

    %{imported: imported, skipped: 0, errors: Enum.reverse(errors), format: :moneymoney_portfolio}
  end

  defp import_security(security, user_id) when is_map(security) do
    name = blank_to_nil(security["name"])

    with :ok <- ensure_present(name, "Wertpapier ohne Namen"),
         {:ok, depot} <- find_or_create_depot(security, user_id),
         {:ok, quantity} <- required_decimal(security["quantity"], "Stückzahl fehlt") do
      attrs = %{
        name: name,
        isin: blank_to_nil(security["isin"]),
        symbol: blank_to_nil(security["symbol"]),
        type: holding_type(security["assetClass"]),
        quantity: quantity,
        purchase_price: decimal_or_nil(security["purchasePrice"]),
        currency: blank_to_nil(security["currency"]) || "EUR",
        current_price: decimal_or_nil(security["marketPrice"]),
        price_updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }

      changeset =
        case find_holding(depot, attrs) do
          nil -> Holding.changeset(%Holding{depot_id: depot.id}, attrs)
          holding -> Holding.changeset(holding, attrs)
        end

      case Repo.insert_or_update(changeset) do
        {:ok, holding} -> {:ok, holding}
        {:error, changeset} -> {:error, format_changeset(changeset)}
      end
    end
  end

  defp import_security(_security, _user_id), do: {:error, "Wertpapier ist kein Objekt"}

  defp find_or_create_depot(security, user_id) do
    name = blank_to_nil(security["accountName"]) || "MoneyMoney-Depot"
    external_id = external_id(security["accountUuid"])

    case find_depot(user_id, name, external_id) do
      nil ->
        %Depot{user_id: user_id}
        |> Depot.changeset(%{name: name})
        |> Ecto.Changeset.put_change(:external_id, external_id)
        |> Repo.insert()

      depot ->
        {:ok, depot}
    end
  end

  defp find_depot(user_id, name, external_id) do
    from(d in Depot,
      where: d.user_id == ^user_id and (d.name == ^name or d.external_id == ^external_id)
    )
    |> limit(1)
    |> Repo.one()
  end

  # Holdings are matched by ISIN when the export has one, otherwise by name —
  # matching on both would never find a holding whose ISIN was added manually.
  defp find_holding(depot, %{isin: nil, name: name}) do
    from(h in Holding, where: h.depot_id == ^depot.id and h.name == ^name)
    |> limit(1)
    |> Repo.one()
  end

  defp find_holding(depot, %{isin: isin}) do
    from(h in Holding, where: h.depot_id == ^depot.id and h.isin == ^isin)
    |> limit(1)
    |> Repo.one()
  end

  defp holding_type(nil), do: "Sonstiges"

  defp holding_type(asset_class) when is_binary(asset_class) do
    case String.downcase(asset_class) do
      "stocks" -> "Aktie"
      "stock" -> "Aktie"
      "etfs" -> "ETF"
      "etf" -> "ETF"
      "funds" -> "Fonds"
      "fund" -> "Fonds"
      "bonds" -> "Anleihe"
      "bond" -> "Anleihe"
      _ -> "Sonstiges"
    end
  end

  ## Categories

  defp import_categories(categories, opts) do
    user_id = Keyword.fetch!(opts, :user_id)

    # The export is a flat list in tree order; `indentation` gives the depth.
    # `stack` holds the enclosing groups as `{indentation, name}`.
    {imported, errors, _stack} =
      categories
      |> Enum.with_index(1)
      |> Enum.reduce({0, [], []}, fn {category, line}, {count, errors, stack} ->
        stack = enclosing(stack, category)

        case import_category(category, Enum.map(stack, &elem(&1, 1)), user_id) do
          {:group, name} -> {count, errors, stack ++ [{indentation(category), name}]}
          :skip -> {count, errors, stack}
          {:ok, _group} -> {count + 1, errors, stack}
          {:error, reason} -> {count, [{line, reason} | errors], stack}
        end
      end)

    %{
      imported: imported,
      skipped: 0,
      errors: Enum.reverse(errors),
      format: :moneymoney_categories
    }
  end

  # Groups enclosing an entry are those with a smaller indentation.
  defp enclosing(stack, category) do
    depth = indentation(category)
    Enum.take_while(stack, fn {group_depth, _name} -> group_depth < depth end)
  end

  defp indentation(%{"indentation" => depth}) when is_integer(depth), do: depth
  defp indentation(_), do: 0

  # Only categories with a budget are written. Importing every MoneyMoney
  # default category would fill the category list with rows that carry no
  # information; the ones a booking actually uses are created by the
  # transaction import. Groups only feed the path of the categories below them.
  defp import_category(%{"group" => true} = group, _path, _user_id) do
    case CategoryImport.normalize(group["name"]) do
      nil -> :skip
      name -> {:group, name}
    end
  end

  defp import_category(category, path, user_id) when is_map(category) do
    with {:ok, budget} <- budget_attrs(category["budget"]),
         leaf when not is_nil(leaf) <- CategoryImport.normalize(category["name"]),
         name = Enum.join(path ++ [leaf], "\\"),
         %{} = groups <- CategoryImport.resolve(user_id, [name]) do
      from(g in Finance.TransactionGroup, where: g.id == ^groups[name])
      |> Repo.one()
      |> Ecto.Changeset.change(budget)
      |> Repo.update()
    else
      nil -> :skip
      :skip -> :skip
    end
  end

  defp import_category(_category, _path, _user_id), do: {:error, "Kategorie ist kein Objekt"}

  # MoneyMoney budgets carry their period; the amount is the limit for one
  # full period, like `transaction_groups.budget_amount`.
  defp budget_attrs(%{"period" => period, "amount" => amount})
       when period in ~w(monthly quarterly yearly) do
    {:ok, %{budget_amount: decimal_or_nil(amount), budget_interval: period}}
  end

  defp budget_attrs(_budget), do: :skip

  ## Helpers

  defp date(nil), do: {:ok, nil}

  defp date(value) when is_binary(value) do
    with {:error, _} <- DateTime.from_iso8601(value),
         {:error, _} <- Date.from_iso8601(String.slice(value, 0, 10)) do
      {:error, "ungültiges Datum: #{inspect(value)}"}
    else
      {:ok, %DateTime{} = datetime, _offset} -> {:ok, DateTime.to_date(datetime)}
      {:ok, %Date{} = date} -> {:ok, date}
    end
  end

  defp date(value), do: {:error, "ungültiges Datum: #{inspect(value)}"}

  defp date_or_nil(value) do
    case date(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp decimal(value) when is_integer(value), do: {:ok, Decimal.new(value)}
  defp decimal(value) when is_float(value), do: {:ok, Decimal.from_float(value)}

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _ -> {:error, "ungültiger Betrag: #{inspect(value)}"}
    end
  end

  defp decimal(_), do: {:error, "ungültiger Betrag"}

  defp decimal_or_nil(value) do
    case decimal(value) do
      {:ok, decimal} -> decimal
      _ -> nil
    end
  end

  defp required_decimal(value, reason) do
    case decimal(value) do
      {:ok, decimal} -> {:ok, decimal}
      _ -> {:error, reason}
    end
  end

  defp ensure_present(value, reason) do
    if is_nil(value), do: {:error, reason}, else: :ok
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  defp format_changeset(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {field, {msg, _opts}} -> "#{field}: #{msg}" end)
  end

  defp unknown_format do
    %{imported: 0, skipped: 0, errors: [{1, "unbekannter plist-Export"}], format: :unknown}
  end
end
