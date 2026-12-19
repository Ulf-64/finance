defmodule Finance.MoneyMoney.DatabaseImport do
  @moduledoc """
  Imports a MoneyMoney SQLite database into the app.

  The source database is opened read-only by `Finance.MoneyMoney.Database`.
  This module maps the MoneyMoney tables onto the app's schemas:

    * `account_groups` / `category_groups` → their app trees
    * `accounts` → `accounts` (cash) and `depots` (portfolio accounts)
    * `categories` → `transaction_groups` + `rules`
    * `transactions` → `transactions` including split parents and parts
    * `securities` → `holdings`
    * `recipients` → `recipients`

  MoneyMoney stores several objects as BLOBs (`balances`, `userdata`,
  `payments.data`, statement identifiers). The import does not decode them.
  Balances come from the readable `balance_chart` table when available;
  budgets, payment templates and statement PDFs are not imported yet. The
  caller gets a warning list so the user knows what is missing.

  Re-importing the same database is idempotent for transactions: rows get a
  stable `external_id` (`moneymoney:<identifier>`) and existing ids are
  skipped. Accounts, depots, categories and holdings are matched by their
  external id, IBAN or name and updated in place.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.AccountGroup
  alias Finance.CategoryGroup
  alias Finance.Depot
  alias Finance.Holding
  alias Finance.MoneyMoney.Database
  alias Finance.Recipient
  alias Finance.Repo
  alias Finance.Rule
  alias Finance.Transaction
  alias Finance.TransactionGroup
  alias Finance.Transactions.CategoryImport
  alias Finance.Transactions.ImportWriter

  @type summary :: %{
          schema_version: non_neg_integer(),
          account_groups: non_neg_integer(),
          accounts: non_neg_integer(),
          depots: non_neg_integer(),
          category_groups: non_neg_integer(),
          categories: non_neg_integer(),
          rules: non_neg_integer(),
          transactions: non_neg_integer(),
          split_parts: non_neg_integer(),
          holdings: non_neg_integer(),
          recipients: non_neg_integer(),
          skipped_transactions: non_neg_integer(),
          errors: [{String.t(), String.t()}],
          warnings: [String.t()]
        }

  @doc """
  Imports `path` for `opts[:user_id]`.

  Options:

    * `:user_id` — required owner
    * `:password` — MoneyMoney database password, or `nil`
  """
  @spec import(Path.t(), keyword()) :: {:ok, summary()} | {:error, term()}
  def import(path, opts) when is_binary(path) do
    user_id = Keyword.fetch!(opts, :user_id)
    password = Keyword.get(opts, :password)

    with {:ok, conn} <- Database.open(path, password) do
      try do
        with :ok <- Database.validate_schema(conn),
             {:ok, version} <- Database.user_version(conn) do
          summary =
            conn
            |> do_import(user_id)
            |> Map.put(:schema_version, version)
            |> maybe_warn_version(version)

          ImportWriter.announce_import(user_id, summary.transactions)
          {:ok, summary}
        end
      rescue
        error ->
          {:error, Exception.message(error)}
      after
        Database.close(conn)
      end
    end
  end

  defp maybe_warn_version(summary, 220), do: summary

  defp maybe_warn_version(summary, version) do
    Map.update!(summary, :warnings, fn warnings ->
      [
        "MoneyMoney-Schema-Version #{version} (erwartet 220); der Import wurde trotzdem versucht."
        | warnings
      ]
    end)
  end

  ## Orchestration

  defp do_import(conn, user_id) do
    banks = fetch_banks(conn)
    balances = fetch_balances(conn)

    state = %{
      user_id: user_id,
      banks: Map.new(banks, &{&1["rowid"], &1}),
      account_group_ids: %{},
      account_ids: %{},
      account_currencies: %{},
      depot_ids: %{},
      category_group_ids: %{},
      category_ids: %{},
      counts: %{
        account_groups: 0,
        accounts: 0,
        depots: 0,
        category_groups: 0,
        categories: 0,
        rules: 0,
        transactions: 0,
        split_parts: 0,
        holdings: 0,
        recipients: 0,
        skipped_transactions: 0,
        skipped_recipients: 0
      },
      errors: [],
      warnings: [
        "Budgets werden nicht importiert (MoneyMoney speichert sie im userdata-BLOB).",
        "Kontoauszüge und PDFs werden nicht importiert.",
        "Zahlungen, Vorlagen und Daueraufträge werden nicht importiert.",
        "Mehrwährungssalden werden nur in der Hauptwährung übernommen.",
        "Bankverbindungen werden nicht verknüpft; die Konten werden als manuelle Konten angelegt."
      ]
    }

    state =
      conn
      |> fetch_account_groups()
      |> import_account_groups(state)

    state =
      conn
      |> fetch_accounts()
      |> import_accounts(balances, state)

    state =
      conn
      |> fetch_category_groups()
      |> import_category_groups(state)

    state =
      conn
      |> fetch_categories()
      |> import_categories(state)

    state =
      conn
      |> fetch_transactions()
      |> import_transactions(state)

    state =
      conn
      |> fetch_securities()
      |> import_securities(state)

    conn
    |> fetch_recipients()
    |> import_recipients(state)
    |> summary()
  end

  defp summary(state) do
    %{
      account_groups: state.counts.account_groups,
      accounts: state.counts.accounts,
      depots: state.counts.depots,
      category_groups: state.counts.category_groups,
      categories: state.counts.categories,
      rules: state.counts.rules,
      transactions: state.counts.transactions,
      split_parts: state.counts.split_parts,
      holdings: state.counts.holdings,
      recipients: state.counts.recipients,
      skipped_transactions: state.counts.skipped_transactions,
      errors: Enum.reverse(state.errors),
      warnings: Enum.reverse(state.warnings)
    }
  end

  ## Fetches

  defp fetch_banks(conn) do
    query!(conn, "SELECT rowid, name, bankcode FROM banks")
  end

  defp fetch_account_groups(conn) do
    query!(conn, """
    SELECT rowid, name, group_key, sort, icon, expanded, sidebar, perspective
    FROM account_groups
    """)
  end

  defp fetch_accounts(conn) do
    query!(conn, """
    SELECT rowid, bank_key, account, subaccount, bankcode, portfolio, iban, bic,
           currency, name, owner, kind, type, sort, icon, overdraft_limit,
           available_funds, initial_balance, perspective, group_key, error
    FROM accounts
    """)
  end

  defp fetch_category_groups(conn) do
    query!(conn, """
    SELECT rowid, name, group_key, sort, color, expanded, currency, perspective
    FROM category_groups
    """)
  end

  defp fetch_categories(conn) do
    query!(conn, """
    SELECT rowid, name, type, perspective, group_key, sort, color, rules,
           apply_to_account, currency, is_valid_sum
    FROM categories
    """)
  end

  defp fetch_transactions(conn) do
    query!(conn, """
    SELECT rowid, local_account_key, amount, currency, timestamp, value_timestamp,
           pn, eref, mref, kref, cred, dept, rtcd, rtrn, ocmt, ocmt_cur,
           chgs, chgs_cur, coam, coam_cur, oamt, oamt_cur, exch, abwe, abwa,
           seq, comment, booked, nopretty, unformatted_type, unformatted_name,
           unformatted_purpose, identifier, name, visited, checkmark, splitted,
           split_key, reverse_key, category_key, attachment
    FROM transactions
    ORDER BY rowid
    """)
  end

  defp fetch_securities(conn) do
    query!(conn, """
    SELECT rowid, account_key, ident, isin, wpn, symbol, quantity, quantity_cur,
           amount, amount_cur, ocmt, ocmt_cur, purchase, purchase_cur, price,
           price_cur, exch, trade_date, purchase_tsp, market, comment, visited,
           deleted, asset_class
    FROM securities
    """)
  end

  defp fetch_recipients(conn) do
    query!(conn, """
    SELECT rowid, local_account_key, name, owner, account, subaccount, bankcode,
           iban, bic, type
    FROM recipients
    """)
  end

  defp fetch_balances(conn) do
    conn
    |> query!("""
    SELECT account_key, currency, balance, MAX(timestamp) AS timestamp
    FROM balance_chart
    GROUP BY account_key, currency
    """)
    |> Enum.group_by(& &1["account_key"])
  end

  defp query!(conn, sql) do
    case Database.query(conn, sql) do
      {:ok, rows} -> rows
      {:error, reason} -> raise "MoneyMoney-Abfrage fehlgeschlagen: #{inspect(reason)}"
    end
  end

  ## Account groups

  defp import_account_groups(rows, state) do
    insert = fn row, parent_id -> insert_account_group(row, parent_id, state.user_id) end
    {ids, count, errors} = resolve_tree(rows, insert)

    state
    |> Map.put(:account_group_ids, ids)
    |> count(:account_groups, count)
    |> add_errors(errors)
  end

  defp find_account_group(user_id, name, nil) do
    from(g in AccountGroup,
      where: g.user_id == ^user_id and g.name == ^name and is_nil(g.parent_id)
    )
    |> Repo.one()
  end

  defp find_account_group(user_id, name, parent_id) do
    Repo.get_by(AccountGroup, user_id: user_id, name: name, parent_id: parent_id)
  end

  defp insert_account_group(row, parent_id, user_id) do
    name = clip(clean(row["name"]), 80)

    if is_nil(name) do
      {:error, "Kontogruppe ohne Namen übersprungen"}
    else
      attrs = %{
        name: name,
        parent_id: parent_id,
        icon: clip(clean(row["icon"]), 60),
        sort: max(int(row["sort"]) || 0, 0),
        perspective: clean(row["perspective"]),
        expanded: bool(row["expanded"]),
        sidebar: bool(row["sidebar"])
      }

      existing = find_account_group(user_id, name, parent_id)
      group = existing || %AccountGroup{user_id: user_id}

      changeset =
        group
        |> AccountGroup.changeset(attrs)
        |> Ecto.Changeset.put_change(:raw, raw(row, ~w(perspective sort expanded sidebar)))

      case Repo.insert_or_update(changeset) do
        {:ok, group} -> {:ok, group.id, if(existing, do: :updated, else: :inserted)}
        {:error, changeset} -> {:error, "Kontogruppe #{name}: #{changeset_error(changeset)}"}
      end
    end
  end

  ## Accounts and depots

  defp import_accounts(rows, balances, state) do
    Enum.reduce(rows, state, fn row, state ->
      if int(row["portfolio"]) == 1 do
        import_depot(row, state)
      else
        import_cash_account(row, balances, state)
      end
    end)
  end

  defp import_cash_account(row, balances, state) do
    name = clip(clean(row["name"]), 100)

    if is_nil(name) do
      add_error(state, "Konto", "Konto ohne Namen (rowid #{row["rowid"]}) übersprungen")
    else
      bank = bank_name(row["bank_key"], state.banks)
      iban = clean(row["iban"])
      external_id = "moneymoney:account:#{row["rowid"]}"
      account_group_id = Map.get(state.account_group_ids, row["group_key"])
      {balance, balance_date} = account_balance(row, balances)
      currency = currency(clean(row["currency"]))

      attrs = %{
        name: name,
        iban: iban,
        bank: bank,
        balance: balance || Decimal.new(0),
        balance_date: balance_date,
        type: account_type(row),
        owner: clip(clean(row["owner"]), 120),
        overdraft_limit: decimal(row["overdraft_limit"], 2),
        icon: clip(clean(row["icon"]), 60),
        sort: max(int(row["sort"]) || 0, 0),
        perspective: clean(row["perspective"]),
        currency: currency,
        account_group_id: account_group_id
      }

      existing = find_account(state.user_id, iban, external_id)
      account = existing || %Account{user_id: state.user_id}

      changeset =
        account
        |> Account.changeset(attrs)
        |> Ecto.Changeset.put_change(:external_id, external_id)
        |> Ecto.Changeset.put_change(:available_balance, decimal(row["available_funds"], 2))
        |> Ecto.Changeset.put_change(:balance_updated_at, now())
        |> Ecto.Changeset.put_change(:raw, account_raw(row))

      case Repo.insert_or_update(changeset) do
        {:ok, account} ->
          state
          |> put_in([:account_ids, row["rowid"]], account.id)
          |> put_in([:account_currencies, row["rowid"]], account.currency || currency)
          |> increment(:accounts)

        {:error, changeset} ->
          # A malformed IBAN must not block the account. Retry without it.
          if iban do
            retry_account_without_iban(changeset, row, state)
          else
            add_error(state, "Konto #{name}", changeset_error(changeset))
          end
      end
    end
  end

  defp retry_account_without_iban(changeset, row, state) do
    changeset = Ecto.Changeset.put_change(changeset, :iban, nil)

    case Repo.insert_or_update(changeset) do
      {:ok, account} ->
        state
        |> put_in([:account_ids, row["rowid"]], account.id)
        |> put_in([:account_currencies, row["rowid"]], account.currency || "EUR")
        |> increment(:accounts)
        |> add_warning(
          "Konto #{account.name}: IBAN aus MoneyMoney ungültig, ohne IBAN übernommen."
        )

      {:error, changeset} ->
        add_error(state, "Konto #{row["name"]}", changeset_error(changeset))
    end
  end

  defp import_depot(row, state) do
    name = clip(clean(row["name"]), 100) || "MoneyMoney-Depot"
    external_id = "moneymoney:depot:#{row["rowid"]}"
    bank = bank_name(row["bank_key"], state.banks)

    existing =
      Repo.get_by(Depot, user_id: state.user_id, external_id: external_id) ||
        Repo.get_by(Depot, user_id: state.user_id, name: name)

    depot = existing || %Depot{user_id: state.user_id}

    changeset =
      depot
      |> Depot.changeset(%{name: name, bank: bank})
      |> Ecto.Changeset.put_change(:external_id, external_id)
      |> Ecto.Changeset.put_change(
        :raw,
        raw(row, ~w(bank_key account subaccount bankcode portfolio group_key perspective))
      )

    case Repo.insert_or_update(changeset) do
      {:ok, depot} ->
        state
        |> put_in([:depot_ids, row["rowid"]], depot.id)
        |> increment(:depots)

      {:error, changeset} ->
        add_error(state, "Depot #{name}", changeset_error(changeset))
    end
  end

  defp find_account(user_id, iban, external_id) do
    Repo.get_by(Account, user_id: user_id, external_id: external_id) ||
      (iban && Repo.get_by(Account, user_id: user_id, iban: iban))
  end

  defp account_balance(row, balances) do
    rows = Map.get(balances, row["rowid"], [])
    main_currency = currency(clean(row["currency"]))
    chart = Enum.find(rows, &(&1["currency"] == main_currency)) || List.first(rows)

    cond do
      chart ->
        {decimal(chart["balance"], 2) || decimal(row["initial_balance"], 2),
         epoch_date(chart["timestamp"])}

      row["initial_balance"] != nil ->
        {decimal(row["initial_balance"], 2), nil}

      true ->
        {nil, nil}
    end
  end

  defp account_type(row) do
    name = String.downcase(clean(row["name"]) || "")

    cond do
      String.contains?(name, "kreditkarte") -> "Kreditkarte"
      String.contains?(name, "paypal") -> "PayPal"
      String.contains?(name, "bargeld") -> "Bargeld"
      String.contains?(name, "tagesgeld") or String.contains?(name, "sparkonto") -> "Sparkonto"
      String.contains?(name, "festgeld") -> "Festgeld"
      String.contains?(name, "versicherung") -> "Versicherung"
      String.contains?(name, "depot") -> "Depot"
      true -> "Girokonto"
    end
  end

  defp account_raw(row) do
    raw(
      row,
      ~w(bank_key account subaccount bankcode portfolio bic kind type initial_balance available_funds group_key error)
    )
  end

  ## Category groups

  defp import_category_groups(rows, state) do
    insert = fn row, parent_id -> insert_category_group(row, parent_id, state.user_id) end
    {ids, count, errors} = resolve_tree(rows, insert)

    state
    |> Map.put(:category_group_ids, ids)
    |> count(:category_groups, count)
    |> add_errors(errors)
  end

  defp find_category_group(user_id, name, nil) do
    from(g in CategoryGroup,
      where: g.user_id == ^user_id and g.name == ^name and is_nil(g.parent_id)
    )
    |> Repo.one()
  end

  defp find_category_group(user_id, name, parent_id) do
    Repo.get_by(CategoryGroup, user_id: user_id, name: name, parent_id: parent_id)
  end

  defp insert_category_group(row, parent_id, user_id) do
    name = clip(clean(row["name"]), 80)

    if is_nil(name) do
      {:error, "Kategoriengruppe ohne Namen übersprungen"}
    else
      attrs = %{
        name: name,
        parent_id: parent_id,
        color: color(row["color"]),
        currency: currency(row["currency"])
      }

      existing = find_category_group(user_id, name, parent_id)
      group = existing || %CategoryGroup{user_id: user_id}

      changeset =
        group
        |> CategoryGroup.changeset(attrs)
        |> Ecto.Changeset.put_change(:raw, raw(row, ~w(perspective sort expanded)))

      case Repo.insert_or_update(changeset) do
        {:ok, group} -> {:ok, group.id, if(existing, do: :updated, else: :inserted)}
        {:error, changeset} -> {:error, "Kategoriengruppe #{name}: #{changeset_error(changeset)}"}
      end
    end
  end

  ## Categories and rules

  defp import_categories(rows, state) do
    group_paths = category_group_paths(state)

    Enum.reduce(rows, state, fn row, state ->
      import_category(row, group_paths, state)
    end)
  end

  defp import_category(row, group_paths, state) do
    name = clean(row["name"])

    if is_nil(name) do
      add_error(state, "Kategorie", "Kategorie ohne Namen (rowid #{row["rowid"]}) übersprungen")
    else
      path =
        if String.contains?(name, "\\") do
          name
        else
          group_paths
          |> Map.get(row["group_key"], [])
          |> Kernel.++([name])
          |> Enum.join("\\")
        end

      category_id =
        case CategoryImport.resolve(state.user_id, [path]) do
          %{} = resolved -> Map.get(resolved, CategoryImport.normalize(path))
          _ -> nil
        end

      if is_nil(category_id) do
        add_error(state, "Kategorie #{path}", "konnte nicht angelegt werden")
      else
        category = Repo.get!(TransactionGroup, category_id)
        apply_account_id = Map.get(state.account_ids, row["apply_to_account"])

        attrs = %{
          name: category.name,
          color: color(row["color"]),
          currency: currency(row["currency"]),
          apply_to_account_id: apply_account_id,
          raw: raw(row, ~w(type perspective sort apply_to_account is_valid_sum))
        }

        case update_category(category, attrs) do
          {:ok, category} ->
            state
            |> put_in([:category_ids, row["rowid"]], category.id)
            |> increment(:categories)
            |> import_rule(row, category, state.user_id)

          {:error, changeset} ->
            add_error(state, "Kategorie #{path}", changeset_error(changeset))
        end
      end
    end
  end

  defp update_category(category, attrs) do
    changeset =
      category
      |> TransactionGroup.changeset(attrs)
      |> Ecto.Changeset.put_change(:raw, attrs[:raw])

    case Repo.update(changeset) do
      {:ok, category} ->
        {:ok, category}

      {:error, _changeset} ->
        # Color/currency are cosmetic; retry with safe defaults before failing.
        attrs = Map.merge(attrs, %{color: nil, currency: "EUR"})

        changeset =
          category
          |> TransactionGroup.changeset(attrs)
          |> Ecto.Changeset.put_change(:raw, attrs[:raw])

        case Repo.update(changeset) do
          {:ok, category} -> {:ok, category}
          {:error, _changeset} -> {:error, changeset}
        end
    end
  end

  defp import_rule(state, row, category, user_id) do
    expression = clean(row["rules"])

    if is_nil(expression) do
      state
    else
      existing =
        Repo.get_by(Rule, user_id: user_id, group_id: category.id, name: category.name) ||
          Repo.get_by(Rule, user_id: user_id, group_id: category.id, expression: expression)

      attrs = %{
        name: category.name,
        group_id: category.id,
        expression: expression,
        position: int(row["rowid"]) || 0,
        active: true
      }

      result =
        if existing do
          Repo.update(Rule.changeset(existing, attrs))
        else
          Repo.insert(Rule.changeset(%Rule{user_id: user_id}, attrs))
        end

      case result do
        {:ok, _rule} ->
          increment(state, :rules)

        {:error, changeset} ->
          add_warning(
            state,
            "Regel für #{category.name} nicht übernommen: #{changeset_error(changeset)}"
          )
      end
    end
  end

  defp category_group_paths(state) do
    # The app's category group tree is already imported. Walk the MoneyMoney
    # rows to reconstruct the path names; the row ids are stable in the source.
    # We do not have the raw rows here, so derive paths from the app tree by id.
    Map.new(state.category_group_ids, fn {mm_id, app_id} ->
      {mm_id, category_group_path(app_id)}
    end)
  end

  defp category_group_path(nil), do: []

  defp category_group_path(group_id) do
    case Repo.get(CategoryGroup, group_id) do
      nil -> []
      group -> category_group_path(group.parent_id) ++ [group.name]
    end
  end

  ## Transactions

  defp import_transactions(rows, state) do
    existing = existing_transaction_ids(state.user_id)

    {prepared, state} =
      Enum.reduce(rows, {[], state}, fn row, {prepared, state} ->
        account_id = Map.get(state.account_ids, row["local_account_key"])

        cond do
          is_nil(account_id) ->
            {prepared, increment(state, :skipped_transactions)}

          true ->
            case transaction_attrs(row, account_id, state) do
              {:ok, attrs} ->
                entry = %{
                  rowid: row["rowid"],
                  external_id: attrs.external_id,
                  splitted: attrs.splitted,
                  split_key: row["split_key"],
                  attrs: attrs
                }

                {[entry | prepared], state}

              {:error, reason} ->
                {prepared, add_error(state, "Umsatz rowid #{row["rowid"]}", reason)}
            end
        end
      end)

    prepared = Enum.reverse(prepared)

    # Existing rows are skipped, but their ids are needed to attach new split
    # parts to an already-imported parent.
    rowid_to_id =
      Enum.reduce(prepared, %{}, fn entry, acc ->
        case Map.get(existing, entry.external_id) do
          nil -> acc
          id -> Map.put(acc, entry.rowid, id)
        end
      end)

    state =
      state
      |> count(
        :skipped_transactions,
        Enum.count(prepared, &Map.has_key?(existing, &1.external_id))
      )

    {rowid_to_id, state} =
      prepared
      |> Enum.filter(&(&1.splitted == 1 and not Map.has_key?(existing, &1.external_id)))
      |> Enum.reduce({rowid_to_id, state}, fn entry, {ids, state} ->
        case insert_split_parent(entry.attrs) do
          {:ok, id} -> {Map.put(ids, entry.rowid, id), increment(state, :transactions)}
          {:error, reason} -> {ids, add_error(state, "Split-Kopf rowid #{entry.rowid}", reason)}
        end
      end)

    state =
      prepared
      |> Enum.filter(&(&1.splitted == 2 and not Map.has_key?(existing, &1.external_id)))
      |> Enum.reduce(state, fn entry, state ->
        case Map.get(rowid_to_id, entry.split_key) do
          nil ->
            add_error(state, "Split-Teil rowid #{entry.rowid}", "Elternumsatz fehlt")

          parent_id ->
            attrs = entry.attrs |> Map.put(:splitted, 2) |> Map.put(:split_key, parent_id)

            case Repo.insert(Ecto.Changeset.change(%Transaction{}, attrs)) do
              {:ok, _} ->
                increment(state, :split_parts)

              {:error, changeset} ->
                add_error(state, "Split-Teil rowid #{entry.rowid}", changeset_error(changeset))
            end
        end
      end)

    normal_attrs =
      prepared
      |> Enum.filter(&(&1.splitted == 0 and not Map.has_key?(existing, &1.external_id)))
      |> Enum.map(fn entry ->
        entry.attrs |> Map.put(:splitted, 0) |> Map.put(:split_key, nil)
      end)

    normal_attrs
    |> Enum.chunk_every(500)
    |> Enum.reduce(state, fn chunk, state ->
      {imported, skipped} = ImportWriter.bulk_insert(chunk, state.user_id)

      state
      |> count(:transactions, imported)
      |> count(:skipped_transactions, skipped)
    end)
  end

  defp insert_split_parent(attrs) do
    attrs = attrs |> Map.put(:splitted, 1) |> Map.put(:split_key, nil)

    case Repo.insert(Ecto.Changeset.change(%Transaction{}, attrs)) do
      {:ok, parent} ->
        parent = parent |> Ecto.Changeset.change(split_key: parent.id) |> Repo.update!()
        {:ok, parent.id}

      {:error, changeset} ->
        {:error, changeset_error(changeset)}
    end
  end

  defp transaction_attrs(row, account_id, state) do
    booking_date = epoch_date(row["timestamp"]) || epoch_date(row["value_timestamp"])
    amount = decimal(row["amount"], 2)

    cond do
      is_nil(booking_date) ->
        {:error, "Buchungsdatum fehlt"}

      is_nil(amount) ->
        {:error, "Betrag fehlt"}

      true ->
        name = clean(row["name"]) || clean(row["unformatted_name"])
        {payer, payee} = counterparty(name, amount)

        currency =
          clean(row["currency"]) ||
            Map.get(state.account_currencies, row["local_account_key"], "EUR")

        group_id = Map.get(state.category_ids, row["category_key"])

        {:ok,
         %{
           user_id: state.user_id,
           account_id: account_id,
           booking_date: booking_date,
           value_date: epoch_date(row["value_timestamp"]) || booking_date,
           status: status(row["booked"]),
           payer: payer,
           payee: payee,
           purpose: clean(row["unformatted_purpose"]),
           transaction_type: clean(row["unformatted_type"]),
           iban: nil,
           amount: amount,
           currency: currency,
           creditor_id: clean(row["cred"]),
           mandate_reference: clean(row["mref"]),
           customer_reference: clean(row["kref"]),
           end_to_end_reference: clean(row["eref"]),
           purpose_code: nil,
           original_amount: decimal(row["ocmt"], 2),
           original_currency: clean(row["ocmt_cur"]),
           exchange_rate: decimal(row["exch"], 8),
           charges: decimal(row["chgs"], 2),
           charges_currency: clean(row["chgs_cur"]),
           compensation_amount: decimal(row["coam"], 2),
           compensation_currency: clean(row["coam_cur"]),
           original_eur_amount: original_eur_amount(row),
           notes: clean(row["comment"]),
           checked: bool(row["checkmark"]),
           splitted: int(row["splitted"]) || 0,
           split_key: row["split_key"],
           external_id: transaction_external_id(row),
           group_id: group_id,
           category_source: if(group_id, do: "import", else: nil),
           tags: [],
           raw: row
         }}
    end
  end

  defp original_eur_amount(row) do
    if clean(row["oamt_cur"]) in [nil, "EUR"] do
      decimal(row["oamt"], 2)
    end
  end

  defp transaction_external_id(row) do
    id = clean(row["identifier"]) || to_string(row["rowid"])
    "moneymoney:" <> id
  end

  defp existing_transaction_ids(user_id) do
    from(t in Transaction,
      where: t.user_id == ^user_id and like(t.external_id, "moneymoney:%"),
      select: {t.external_id, t.id}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp counterparty(nil, _amount), do: {nil, nil}

  defp counterparty(name, amount) do
    if Decimal.negative?(amount), do: {nil, name}, else: {name, nil}
  end

  defp status(nil), do: "BOOK"
  defp status(1), do: "BOOK"
  defp status(true), do: "BOOK"
  defp status(0), do: "PDNG"
  defp status(false), do: "PDNG"
  defp status(_), do: "BOOK"

  ## Securities and recipients

  defp import_securities(rows, state) do
    Enum.reduce(rows, state, fn row, state ->
      cond do
        int(row["deleted"]) == 1 ->
          state

        true ->
          depot_id = Map.get(state.depot_ids, row["account_key"])

          if is_nil(depot_id) do
            add_warning(state, "Wertpapier #{row["ident"]} ohne Depot übersprungen.")
          else
            import_holding(row, depot_id, state)
          end
      end
    end)
  end

  defp import_holding(row, depot_id, state) do
    name = clean(row["ident"])

    if is_nil(name) do
      add_error(state, "Wertpapier", "Wertpapier ohne Namen übersprungen")
    else
      isin = clean(row["isin"])
      currency = security_currency(row)
      quantity = decimal(row["quantity"], 6) || Decimal.new(0)

      attrs = %{
        name: name,
        isin: isin,
        wkn: clean(row["wpn"]),
        symbol: clean(row["symbol"]),
        type: holding_type(row),
        quantity: quantity,
        nominal: decimal(row["amount"], 2),
        purchase_price: decimal(row["purchase"], 4),
        purchase_date: epoch_date(row["purchase_tsp"]),
        currency: currency,
        current_price: decimal(row["price"], 4),
        price_updated_at: now(),
        market: clean(row["market"]),
        fx_rate_eur: if(currency == "EUR", do: Decimal.new(1), else: nil)
      }

      existing = find_holding(depot_id, name, isin)
      holding = existing || %Holding{depot_id: depot_id}

      changeset =
        holding
        |> Holding.changeset(attrs)
        |> Ecto.Changeset.put_change(
          :raw,
          raw(
            row,
            ~w(account_key ident quantity_cur amount amount_cur ocmt ocmt_cur purchase purchase_cur price price_cur exch trade_date trade_tsp purchase_tsp market comment visited deleted asset_class)
          )
        )

      case Repo.insert_or_update(changeset) do
        {:ok, _holding} -> increment(state, :holdings)
        {:error, changeset} -> add_error(state, "Wertpapier #{name}", changeset_error(changeset))
      end
    end
  end

  defp find_holding(depot_id, name, nil) do
    Repo.get_by(Holding, depot_id: depot_id, name: name)
  end

  defp find_holding(depot_id, name, isin) do
    Repo.get_by(Holding, depot_id: depot_id, isin: isin) ||
      Repo.get_by(Holding, depot_id: depot_id, name: name)
  end

  defp security_currency(row) do
    currency(clean(row["quantity_cur"]) || clean(row["price_cur"]) || clean(row["purchase_cur"]))
  end

  defp holding_type(row) do
    name = String.downcase(clean(row["ident"]) || "")
    asset = int(row["asset_class"])

    cond do
      String.contains?(name, "etf") -> "ETF"
      String.contains?(name, "fonds") -> "Fonds"
      String.contains?(name, "anleihe") or String.contains?(name, "bond") -> "Anleihe"
      asset == 0 -> "Sonstiges"
      asset == 1 -> "Aktie"
      asset == 2 -> "ETF"
      asset == 3 -> "Fonds"
      asset == 4 -> "Anleihe"
      true -> "Aktie"
    end
  end

  defp import_recipients(rows, state) do
    Enum.reduce(rows, state, fn row, state ->
      name = clip(clean(row["name"]), 140)
      iban = normalize_iban(clean(row["iban"]))

      if is_nil(name) or is_nil(iban) do
        increment(state, :skipped_recipients)
      else
        attrs = %{name: name, iban: iban, bic: clean(row["bic"])}
        existing = Repo.get_by(Recipient, user_id: state.user_id, iban: iban)
        recipient = existing || %Recipient{user_id: state.user_id}

        changeset =
          recipient
          |> Recipient.changeset(attrs)
          |> Ecto.Changeset.put_change(
            :raw,
            raw(row, ~w(local_account_key owner account subaccount bankcode type))
          )

        case Repo.insert_or_update(changeset) do
          {:ok, _recipient} -> increment(state, :recipients)
          {:error, _changeset} -> increment(state, :skipped_recipients)
        end
      end
    end)
  end

  defp normalize_iban(nil), do: nil

  defp normalize_iban(iban) do
    iban =
      iban
      |> String.replace(~r/\s+/, "")
      |> String.upcase()

    if Regex.match?(~r/^[A-Z]{2}[0-9A-Z]{13,32}$/, iban), do: iban
  end

  ## Tree resolution

  defp resolve_tree(rows, insert_fun) do
    do_resolve_tree(rows, %{}, %{imported: 0, updated: 0}, [], insert_fun)
  end

  defp do_resolve_tree([], ids, counts, errors, _fun),
    do: {ids, counts.imported + counts.updated, errors}

  defp do_resolve_tree(pending, ids, counts, errors, fun) do
    {ready, waiting} =
      Enum.split_with(pending, fn row ->
        parent = parent_key(row["group_key"])
        is_nil(parent) or Map.has_key?(ids, parent)
      end)

    if ready == [] do
      # A cycle (or a missing parent) must not block the import. Attach the
      # remaining rows at the root and report it.
      {ids, counts, errors} =
        Enum.reduce(pending, {ids, counts, errors}, fn row, {ids, counts, errors} ->
          insert_row(row, nil, ids, counts, errors, fun)
        end)

      {ids, counts.imported + counts.updated,
       ["Gruppen-Zyklus oder fehlender Elternteil; Rest am Root eingehängt." | errors]}
    else
      {ids, counts, errors} =
        Enum.reduce(ready, {ids, counts, errors}, fn row, {ids, counts, errors} ->
          insert_row(row, Map.get(ids, parent_key(row["group_key"])), ids, counts, errors, fun)
        end)

      do_resolve_tree(waiting, ids, counts, errors, fun)
    end
  end

  defp insert_row(row, parent_id, ids, counts, errors, fun) do
    case fun.(row, parent_id) do
      {:ok, id, :inserted} ->
        {Map.put(ids, row["rowid"], id), increment_count(counts, :imported), errors}

      {:ok, id, :updated} ->
        {Map.put(ids, row["rowid"], id), increment_count(counts, :updated), errors}

      {:error, reason} ->
        {ids, counts, [reason | errors]}
    end
  end

  defp parent_key(nil), do: nil
  defp parent_key(0), do: nil
  defp parent_key(key), do: key

  ## State helpers

  defp increment(state, key) do
    Map.update(state, :counts, %{key => 1}, &Map.update(&1, key, 1, fn n -> n + 1 end))
  end

  defp count(state, key, amount) when is_integer(amount) do
    Map.update(
      state,
      :counts,
      %{key => amount},
      &Map.update(&1, key, amount, fn n -> n + amount end)
    )
  end

  defp count(state, _key, _amount), do: state

  defp increment_count(counts, key), do: Map.update(counts, key, 1, &(&1 + 1))

  defp add_error(state, context, message) do
    Map.update!(state, :errors, &[{context, message} | &1])
  end

  defp add_errors(state, errors) do
    Enum.reduce(errors, state, fn error, state ->
      case error do
        {context, message} -> add_error(state, context, message)
        message when is_binary(message) -> add_error(state, "Import", message)
      end
    end)
  end

  defp add_warning(state, warning) do
    Map.update!(state, :warnings, &[warning | &1])
  end

  ## Value helpers

  defp bank_name(nil, _banks), do: nil

  defp bank_name(bank_key, banks) do
    case Map.get(banks, bank_key) do
      nil -> nil
      bank -> clean(bank["name"]) || clean(bank["bankcode"])
    end
  end

  defp clean(nil), do: nil

  defp clean(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean(value) when is_integer(value) or is_float(value), do: to_string(value)
  defp clean(_), do: nil

  defp clip(nil, _max), do: nil
  defp clip(value, max) when is_binary(value), do: String.slice(value, 0, max)

  defp int(nil), do: nil
  defp int(value) when is_integer(value), do: value
  defp int(value) when is_float(value), do: trunc(value)

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, _} -> number
      :error -> nil
    end
  end

  defp int(_), do: nil

  defp bool(nil), do: false
  defp bool(true), do: true
  defp bool(false), do: false
  defp bool(0), do: false
  defp bool(1), do: true
  defp bool(_), do: false

  defp decimal(nil, _scale), do: nil

  defp decimal(value, scale) when is_integer(value),
    do: Decimal.new(value) |> Decimal.round(scale)

  defp decimal(value, scale) when is_float(value),
    do: Decimal.from_float(value) |> Decimal.round(scale)

  defp decimal(value, scale) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, _} -> Decimal.round(decimal, scale)
      :error -> nil
    end
  end

  defp decimal(_value, _scale), do: nil

  defp currency(nil), do: "EUR"

  defp currency(value) do
    value = String.upcase(value)
    if Regex.match?(~r/^[A-Z]{3}$/, value), do: value, else: "EUR"
  end

  defp color(nil), do: nil

  defp color(value) when is_binary(value) do
    value = String.trim(value)

    cond do
      Regex.match?(~r/^#[0-9a-fA-F]{6}$/, value) -> value
      Regex.match?(~r/^[0-9a-fA-F]{6}$/, value) -> "#" <> value
      true -> nil
    end
  end

  defp color(_), do: nil

  defp raw(row, keys), do: Map.take(row, keys)

  defp epoch_date(nil), do: nil
  defp epoch_date(0), do: nil

  defp epoch_date(value) when is_integer(value) do
    value = if value > 10_000_000_000, do: div(value, 1000), else: value

    case DateTime.from_unix(value) do
      {:ok, datetime} ->
        datetime
        |> shift_to_berlin()
        |> DateTime.to_date()

      _ ->
        nil
    end
  end

  defp epoch_date(value) when is_float(value), do: epoch_date(trunc(value))
  defp epoch_date(_), do: nil

  defp shift_to_berlin(datetime) do
    case DateTime.shift_zone(datetime, "Europe/Berlin", Tzdata.TimeZoneDatabase) do
      {:ok, local} -> local
      _ -> datetime
    end
  rescue
    _ -> datetime
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp changeset_error(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {field, {message, _opts}} -> "#{field}: #{message}" end)
  end
end
