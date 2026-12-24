defmodule Finance.Banking.LedgerImport do
  @moduledoc """
  Writes a normalized bank payload into the local ledger.

  The importers produce this shape — the native FinTS client and the broker
  syncs (comdirect REST, Trade Republic web API) — so accounts, balances,
  transactions and depots run through one code path with identical
  dedup/adoption rules.

  Payload:

      %{
        "bank_name" => "comdirect",
        "blz" => "20041111",          # optional, stored as institution_id
        "fetched_at" => "2026-11-11T09:00:00Z",
        "accounts" => [
          %{
            "kind" => "sepa" | "credit_card" | "depot",
            "iban" => "DE...",        # or "accountnumber"
            "currency" => "EUR",
            "type_label" => "Girokonto",
            "owner" => "Max Mustermann", # optional, fills an empty owner
            "balance" => %{"amount" => "12.34", "currency" => "EUR", "date" => "2026-11-11"},
            "transactions" => [
              %{
                "external_id" => "...",
                "booking_date" => "2026-11-10",
                "amount" => "-12.34",
                "currency" => "EUR",
                "payee" => "REWE",
                "purpose" => "Wocheneinkauf"
              }
            ],
            "pending_complete" => true,
            "holdings" => [...]
          }
        ]
      }

  The provider/source labels in `bank_connections` are passed as options.
  """
  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Banking.AccountBalance
  alias Finance.Banking.BankConnection
  alias Finance.Banking.Sync
  alias Finance.CapitalIncomes
  alias Finance.Depot
  alias Finance.Depots
  alias Finance.Holding
  alias Finance.Repo

  @type summary :: %{
          connection_id: integer(),
          accounts: non_neg_integer(),
          depots: non_neg_integer(),
          holdings: non_neg_integer(),
          inserted: non_neg_integer(),
          updated: non_neg_integer(),
          adopted: non_neg_integer(),
          skipped: non_neg_integer()
        }

  @doc """
  Imports one decoded payload. Options:

    * `:provider` — `bank_connections.provider` (default `"fints"`)
    * `:source` — value for `metadata["source"]` (default `"fints_elixir"`)
    * `:institution_id` — overrides `payload["blz"]` as institution id
  """
  @spec import_payload(Scope.t(), map(), keyword()) :: {:ok, summary()} | {:error, term()}
  def import_payload(%Scope{} = scope, payload, opts \\ []) when is_map(payload) do
    with :ok <- validate_payload(payload) do
      result =
        Repo.transaction(fn ->
          connection = upsert_connection!(scope, payload, opts)

          counts =
            payload
            |> Map.get("accounts", [])
            |> Enum.reduce(empty_counts(), fn account, acc ->
              import_account!(scope, connection, account, acc)
            end)

          {connection, counts}
        end)

      case result do
        {:ok, {connection, counts}} ->
          # Recognises capital incomes in the imported bookings. Runs after the
          # transactions are committed; reading the tax report never writes.
          _ = CapitalIncomes.sync(scope)
          announce(scope, counts)
          {:ok, Map.put(counts, :connection_id, connection.id)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  ## Connection

  defp upsert_connection!(scope, payload, opts) do
    provider = Keyword.get(opts, :provider, "fints")
    source = Keyword.get(opts, :source, "fints_elixir")
    bank_name = payload["bank_name"] || payload["bank"] || "Bank"

    attrs = %{
      provider: provider,
      aspsp_name: bank_name,
      aspsp_country: "DE",
      institution_id: Keyword.get(opts, :institution_id) || payload["blz"],
      metadata:
        %{
          "source" => source,
          "blz" => payload["blz"],
          "from" => payload["from"],
          "to" => payload["to"]
        }
        |> put_optional("profile", Keyword.get(opts, :profile))
    }

    connection =
      Repo.get_by(BankConnection,
        user_id: scope.user.id,
        provider: provider,
        aspsp_name: bank_name
      ) ||
        %BankConnection{user_id: scope.user.id}

    {:ok, connection} =
      connection
      |> BankConnection.changeset(attrs)
      |> Repo.insert_or_update()

    connection
    |> BankConnection.sync_changeset(%{
      status: "active",
      last_synced_at: parse_datetime(payload["fetched_at"]) || now(),
      last_error: nil
    })
    |> Repo.update!()
  end

  ## Accounts

  defp import_account!(scope, connection, account, acc) do
    case account["kind"] do
      "depot" -> import_depot!(scope, connection, account, acc)
      _ -> import_ledger_account!(scope, connection, account, acc)
    end
  end

  defp import_ledger_account!(scope, connection, account, acc) do
    external_id = account_external_id!(account)
    iban = account["iban"]
    balance = account["balance"] || %{}
    currency = account["currency"] || balance["currency"] || "EUR"
    captured_at = now()

    attrs = %{
      name: account_name(connection.aspsp_name, account),
      iban: iban,
      bank: connection.aspsp_name,
      type: account_type(account),
      currency: currency,
      external_id: external_id,
      balance: parse_decimal(balance["amount"]) || Decimal.new(0),
      balance_date: parse_date(balance["date"]) || Date.utc_today(),
      available_balance: nil,
      balance_updated_at: captured_at
    }

    existing =
      Repo.get_by(Account,
        user_id: scope.user.id,
        bank_connection_id: connection.id,
        external_id: external_id
      ) ||
        (iban && Repo.get_by(Account, user_id: scope.user.id, iban: iban)) ||
        %Account{user_id: scope.user.id, bank_connection_id: connection.id}

    # The IBAN fallback can belong to another connection or none. Setting the
    # field on the loaded struct is not tracked by Ecto, so put it as a change.
    account_record =
      existing
      |> Account.banking_changeset(attrs)
      |> Ecto.Changeset.put_change(:bank_connection_id, connection.id)
      |> fill_owner(existing, account["owner"])
      |> Repo.insert_or_update!()

    insert_snapshot!(account_record, attrs, captured_at)

    transactions = account["transactions"] || []

    transaction_attrs =
      Enum.map(transactions, &transaction_attrs(&1, account_record, scope))

    {:ok, transaction_counts} =
      Sync.upsert_attrs(account_record, transaction_attrs,
        replace_pending: account["pending_complete"] == true
      )

    merge_counts(acc, %{
      accounts: 1,
      inserted: transaction_counts.inserted,
      updated: transaction_counts.updated,
      adopted: transaction_counts.adopted,
      skipped: transaction_counts.skipped
    })
  end

  ## Depots

  defp import_depot!(scope, connection, account, acc) do
    external_id = "#{connection.provider}:" <> depot_external_id!(account)

    depot =
      Repo.get_by(Depot, user_id: scope.user.id, external_id: external_id) ||
        %Depot{user_id: scope.user.id, external_id: external_id}

    depot =
      depot
      |> Depot.changeset(%{
        name: depot_name(connection.aspsp_name, account),
        bank: connection.aspsp_name
      })
      |> Repo.insert_or_update!()

    # The bank is the source of truth for a synced depot: replace positions
    # wholesale, exactly like the Comdirect depot sync.
    Repo.delete_all(from(h in Holding, where: h.depot_id == ^depot.id))

    holdings =
      account
      |> Map.get("holdings", [])
      |> List.wrap()
      |> Enum.map(&insert_holding!(depot, &1))

    Depots.record_snapshot(depot)

    merge_counts(acc, %{depots: 1, holdings: length(holdings)})
  end

  defp insert_holding!(depot, holding) do
    currency = holding["currency"] || "EUR"

    attrs = %{
      name: holding["name"] || holding["isin"] || "Position",
      isin: holding["isin"],
      symbol: nil,
      type: "Sonstiges",
      quantity: parse_decimal(holding["quantity"]) || Decimal.new(0),
      purchase_price: parse_decimal(holding["acquisition_price"]),
      currency: currency,
      current_price: parse_decimal(holding["price"]),
      price_updated_at: parse_datetime_date(holding["valuation_date"]),
      fx_rate_eur: if(currency == "EUR", do: Decimal.new(1), else: nil)
    }

    %Holding{depot_id: depot.id}
    |> Holding.changeset(attrs)
    |> Repo.insert!()
  end

  defp insert_snapshot!(account, attrs, captured_at) do
    %AccountBalance{account_id: account.id}
    |> AccountBalance.changeset(%{
      balance: attrs.balance,
      available_balance: attrs.available_balance,
      currency: attrs.currency,
      captured_at: captured_at
    })
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:account_id, :captured_at])
  end

  defp transaction_attrs(tx, account, scope) do
    %{
      user_id: scope.user.id,
      account_id: account.id,
      external_id: tx["external_id"],
      booking_date: parse_date(tx["booking_date"]),
      value_date: parse_date(tx["value_date"]),
      status: tx["status"],
      payer: tx["payer"],
      payee: tx["payee"],
      purpose: tx["purpose"],
      transaction_type: tx["transaction_type"],
      iban: tx["iban"],
      amount: parse_decimal(tx["amount"]),
      currency: tx["currency"],
      end_to_end_reference: tx["end_to_end_reference"],
      customer_reference: tx["customer_reference"],
      raw: tx["raw"] || tx
    }
  end

  ## Validation / helpers

  defp validate_payload(%{"accounts" => accounts}) when is_list(accounts) do
    if Enum.all?(accounts, &is_map/1), do: :ok, else: {:error, :invalid_payload}
  end

  defp validate_payload(_payload), do: {:error, :invalid_payload}

  defp account_external_id!(account) do
    account["iban"] || account["accountnumber"] ||
      raise ArgumentError, "imported account without IBAN or account number: #{inspect(account)}"
  end

  defp depot_external_id!(account) do
    account["accountnumber"] || account["iban"] ||
      raise ArgumentError, "imported depot without IBAN or account number: #{inspect(account)}"
  end

  defp account_type(account) do
    account["type_label"] ||
      if(account["kind"] == "credit_card", do: "Kreditkarte", else: "Girokonto")
  end

  defp account_name(bank, account) do
    tail =
      account["iban"] ||
        account["accountnumber"] ||
        "Konto"

    "#{bank} #{account_type(account)} #{String.slice(to_string(tail), -4, 4)}"
  end

  defp depot_name(bank, account) do
    tail =
      account["accountnumber"] ||
        account["iban"] ||
        "Depot"

    product = account["product_name"] || "Depot"

    "#{bank} #{product} #{String.slice(to_string(tail), -4, 4)}"
  end

  # The bank's account holder (FinTS UPD) fills an empty owner, which internal
  # transfers need as payee name. A name the user entered is never replaced.
  defp fill_owner(changeset, %Account{owner: owner}, bank_owner) do
    bank_owner = bank_owner && String.trim(bank_owner)

    if blank?(owner) and not blank?(bank_owner) do
      Ecto.Changeset.put_change(changeset, :owner, bank_owner)
    else
      changeset
    end
  end

  defp blank?(value), do: is_nil(value) or String.trim(value) == ""

  defp put_optional(map, _key, nil), do: map
  defp put_optional(map, key, value), do: Map.put(map, key, value)

  defp parse_datetime_date(nil), do: nil

  defp parse_datetime_date(%Date{} = date) do
    DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
  end

  defp parse_datetime_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
      _ -> nil
    end
  end

  defp parse_datetime_date(_), do: nil

  defp announce(scope, counts) do
    new_rows = counts.inserted + counts.adopted

    if new_rows > 0 do
      Finance.Transactions.broadcast(scope.user.id, {:transactions_imported, new_rows})
      Finance.Transactions.classify_pending_async()
      Finance.Notifications.run_checks_async(scope.user.id)
      Finance.Payments.reconcile_fints_async(scope.user.id)
    end

    :ok
  end

  defp empty_counts do
    %{accounts: 0, depots: 0, holdings: 0, inserted: 0, updated: 0, adopted: 0, skipped: 0}
  end

  defp merge_counts(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  defp parse_date(nil), do: nil
  defp parse_date(%Date{} = date), do: date

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  defp parse_datetime(nil), do: nil

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> DateTime.truncate(datetime, :second)
      _ -> nil
    end
  end

  defp parse_datetime(_), do: nil

  defp parse_decimal(nil), do: nil

  defp parse_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {%Decimal{} = decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp parse_decimal(%Decimal{} = decimal), do: decimal

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
