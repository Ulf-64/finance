defmodule Finance.CapitalIncomes do
  @moduledoc """
  The CapitalIncomes context: interest, dividends and fund distributions,
  imported from the brokers' timelines or recognised in booked account
  transactions. Ownership is inherited through the depot or account.
  """
  import Ecto.Query, warn: false

  require Logger

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.CapitalIncome
  alias Finance.Depot
  alias Finance.Repo
  alias Finance.Transaction

  @pending_statuses ["PDNG", "Vorgemerkt"]

  @kind_tags %{
    "steuer:dividende" => "dividend",
    "steuer:dividend" => "dividend",
    "steuer: dividende" => "dividend",
    "dividende" => "dividend",
    "dividend" => "dividend",
    "steuer:ausschuettung" => "distribution",
    "steuer: ausschuettung" => "distribution",
    "ausschuettung" => "distribution",
    "distribution" => "distribution",
    "steuer:zinsen" => "interest",
    "steuer: zinsen" => "interest",
    "steuer:zins" => "interest",
    "zinsen" => "interest",
    "interest" => "interest"
  }

  @doc """
  Inserts the incomes of a depot or account that are not stored yet; an
  existing `[source, external_id]` is left untouched. All are validated first;
  one invalid income inserts nothing.

  With `dedupe: true`, an income that is already present from another source
  (same date, kind, net amount and security) is skipped.

  Returns `{:ok, inserted_count}` or `{:error, changeset}`.
  """
  def upsert_incomes(owner, attrs_list, opts \\ [])

  def upsert_incomes(%Depot{id: depot_id, user_id: user_id}, attrs_list, opts) do
    upsert(attrs_list, %{depot_id: depot_id}, user_id, [:depot_id, :source, :external_id], opts)
  end

  def upsert_incomes(%Account{id: account_id, user_id: user_id}, attrs_list, opts) do
    upsert(
      attrs_list,
      %{account_id: account_id},
      user_id,
      [:account_id, :source, :external_id],
      opts
    )
  end

  defp upsert(attrs_list, owner, user_id, conflict_target, opts) do
    attrs_list =
      attrs_list
      |> Enum.map(&Map.merge(&1, owner))
      |> maybe_reject_duplicates(user_id, opts[:dedupe])

    changesets = Enum.map(attrs_list, &CapitalIncome.import_changeset/1)

    case Enum.find(changesets, &(not &1.valid?)) do
      nil ->
        Repo.transaction(fn ->
          Enum.count(changesets, fn changeset ->
            # On a conflict the returned struct has no id: nothing was inserted.
            %CapitalIncome{id: id} =
              Repo.insert!(changeset,
                on_conflict: :nothing,
                conflict_target: conflict_target
              )

            not is_nil(id)
          end)
        end)

      invalid ->
        {:error, invalid}
    end
  end

  @doc "Lists the user's incomes, oldest first, with depot and account preloaded."
  def list_incomes(%Scope{} = scope) do
    from(i in CapitalIncome,
      left_join: d in assoc(i, :depot),
      left_join: a in assoc(i, :account),
      where: d.user_id == ^scope.user.id or a.user_id == ^scope.user.id,
      order_by: [asc: i.received_on, asc: i.id],
      preload: [:depot, :account]
    )
    |> Repo.all()
  end

  @doc """
  Recognises dividends, fund distributions and interest in the user's booked
  account transactions and stores the ones not known yet.

  A transaction is recognised by a tax tag set through a rule
  (`steuer:dividende`, `steuer:ausschuettung`, `steuer:zinsen`) or by its
  booking text. Only positive, booked, non-parent bookings count. An income
  already present from another source is skipped so the broker timeline and an
  account booking of the same payment are not counted twice.

  Trade Republic accounts are left to the broker timeline, which knows the
  gross amount and withheld tax.

  Returns `{:ok, inserted_count}`.
  """
  def sync(%Scope{} = scope) do
    existing = list_incomes(scope)
    depots_by_bank = depots_by_bank(scope)

    {inserted, _incomes} =
      scope
      |> candidate_transactions()
      |> Enum.reduce({0, existing}, fn transaction, {count, seen} ->
        case income_attrs(transaction, depots_by_bank) do
          nil ->
            {count, seen}

          attrs ->
            if duplicate?(seen, attrs) do
              {count, seen}
            else
              insert_income(attrs, count, seen)
            end
        end
      end)

    {:ok, inserted}
  end

  defp insert_income(attrs, count, seen) do
    changeset = CapitalIncome.import_changeset(attrs)

    if changeset.valid? do
      case Repo.insert(changeset,
             on_conflict: :nothing,
             conflict_target: conflict_target(attrs)
           ) do
        {:ok, %CapitalIncome{id: nil}} ->
          {count, seen}

        {:ok, income} ->
          {count + 1, [income | seen]}

        {:error, changeset} ->
          Logger.warning("Capital income not stored: #{inspect(changeset.errors)}")
          {count, seen}
      end
    else
      Logger.warning("Capital income not stored: #{inspect(changeset.errors)}")
      {count, seen}
    end
  end

  defp conflict_target(attrs) do
    if Map.get(attrs, :account_id) do
      [:account_id, :source, :external_id]
    else
      [:depot_id, :source, :external_id]
    end
  end

  ## Detection

  defp candidate_transactions(%Scope{user: user}) do
    from(t in Transaction,
      join: a in assoc(t, :account),
      left_join: b in assoc(a, :bank_connection),
      where: a.user_id == ^user.id,
      where: t.amount > 0,
      where: is_nil(t.status) or t.status not in ^@pending_statuses,
      where: t.splitted != 1,
      where: is_nil(b.provider) or b.provider != "trade_republic",
      preload: [account: :bank_connection]
    )
    |> Repo.all()
  end

  defp income_attrs(
         %Transaction{account: %Account{} = account} = transaction,
         depots_by_bank
       ) do
    with kind when is_binary(kind) <- income_kind(transaction),
         %Date{} = received_on <- transaction.booking_date || transaction.value_date do
      %{
        kind: kind,
        isin: isin(transaction),
        name: income_name(transaction, kind),
        received_on: received_on,
        gross_eur: Decimal.abs(transaction.amount),
        tax_withheld_eur: tax_withheld(transaction),
        source: source(account),
        external_id: transaction.external_id || "transaction:#{transaction.id}",
        account_id: account.id,
        depot_id: Map.get(depots_by_bank, normalize_bank(account.bank))
      }
    else
      _other -> nil
    end
  end

  defp income_attrs(_transaction, _depots_by_bank), do: nil

  defp income_kind(transaction) do
    tag_kind(transaction.tags) || text_kind(transaction_text(transaction))
  end

  defp tag_kind(tags) do
    tags
    |> List.wrap()
    |> Enum.map(&normalize_text/1)
    |> Enum.find_value(&Map.get(@kind_tags, &1))
  end

  defp text_kind(text) do
    cond do
      Regex.match?(~r/ausschuettung|distribution/, text) ->
        "distribution"

      Regex.match?(~r/dividende|dividend/, text) ->
        "dividend"

      Regex.match?(~r/zins\w*|\binterest\b|tagesgeld|festgeld/, text) and
          not Regex.match?(~r/sollzins|dispozins|darlehen/, text) ->
        "interest"

      true ->
        nil
    end
  end

  defp transaction_text(transaction) do
    [
      transaction.transaction_type,
      transaction.purpose,
      transaction.payee,
      transaction.payer,
      transaction.customer_reference,
      transaction.end_to_end_reference
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
    |> normalize_text()
  end

  defp isin(transaction) do
    text = transaction_text(transaction) <> " " <> raw_text(transaction.raw)

    case Regex.run(~r/\b([A-Z]{2}[A-Z0-9]{9}[0-9])\b/, String.upcase(text)) do
      [_, isin] -> isin
      _other -> nil
    end
  end

  defp income_name(transaction, kind) when kind in ["dividend", "distribution"] do
    [transaction.payer, transaction.payee]
    |> Enum.find(&present?/1)
    |> case do
      nil -> fallback_name(transaction, kind)
      name -> String.trim(name)
    end
  end

  defp income_name(transaction, kind) do
    transaction.purpose
    |> to_string()
    |> String.split("\n")
    |> Enum.find(&present?/1)
    |> case do
      nil -> fallback_name(transaction, kind)
      name -> String.trim(name)
    end
  end

  defp fallback_name(transaction, kind) do
    [transaction.transaction_type, transaction.payer, transaction.payee]
    |> Enum.find(&present?/1)
    |> case do
      nil -> kind_label(kind)
      name -> String.trim(name)
    end
  end

  defp kind_label("interest"), do: "Zinsen"
  defp kind_label("dividend"), do: "Dividende"
  defp kind_label("distribution"), do: "Ausschüttung"

  defp tax_withheld(%{raw: raw}) when is_map(raw) do
    [
      :tax_withheld_eur,
      "tax_withheld_eur",
      :tax_withheld,
      "tax_withheld",
      :kapitalertragsteuer,
      "kapitalertragsteuer"
    ]
    |> Enum.find_value(fn key -> parse_decimal(Map.get(raw, key)) end)
  end

  defp tax_withheld(_transaction), do: nil

  defp source(%Account{bank: bank} = account) do
    cond do
      is_binary(bank) and String.contains?(normalize_text(bank), "comdirect") -> "comdirect"
      match?(%{provider: "comdirect_rest"}, account.bank_connection) -> "comdirect"
      match?(%{provider: "fints"}, account.bank_connection) -> "fints"
      true -> "account"
    end
  end

  defp source(_account), do: "account"

  defp depots_by_bank(%Scope{user: user}) do
    from(d in Depot,
      where: d.user_id == ^user.id and not is_nil(d.bank),
      select: {d.bank, d.id}
    )
    |> Repo.all()
    |> Enum.group_by(fn {bank, _id} -> normalize_bank(bank) end, fn {_bank, id} -> id end)
    |> Map.new(fn
      {bank, [id]} -> {bank, id}
      {bank, _ids} -> {bank, nil}
    end)
  end

  ## Duplicates across sources

  defp maybe_reject_duplicates(attrs_list, _user_id, false), do: attrs_list

  defp maybe_reject_duplicates(attrs_list, user_id, _dedupe) do
    {kept, _seen} =
      Enum.reduce(attrs_list, {[], existing_incomes(user_id)}, fn attrs, {kept, seen} ->
        if duplicate?(seen, attrs) do
          {kept, seen}
        else
          {[attrs | kept], [attrs | seen]}
        end
      end)

    Enum.reverse(kept)
  end

  defp existing_incomes(user_id) do
    from(i in CapitalIncome,
      left_join: d in assoc(i, :depot),
      left_join: a in assoc(i, :account),
      where: d.user_id == ^user_id or a.user_id == ^user_id
    )
    |> Repo.all()
  end

  # The same payment from a broker timeline and an account booking differs in
  # gross/tax if one side only knows the net payout, so compare the net amount
  # and the security (ISIN, or the name when no ISIN is available).
  defp duplicate?(incomes, attrs) do
    Enum.any?(incomes, fn income ->
      value(income, :received_on) == attr(attrs, :received_on) and
        value(income, :kind) == attr(attrs, :kind) and
        same_net?(income, attrs) and
        same_subject?(income, attrs)
    end)
  end

  defp same_net?(income, attrs) do
    with %Decimal{} = existing_gross <- parse_decimal(value(income, :gross_eur)),
         %Decimal{} = candidate_gross <- parse_decimal(attr(attrs, :gross_eur)) do
      existing =
        Decimal.sub(
          existing_gross,
          parse_decimal(value(income, :tax_withheld_eur)) || Decimal.new(0)
        )

      candidate =
        Decimal.sub(
          candidate_gross,
          parse_decimal(attr(attrs, :tax_withheld_eur)) || Decimal.new(0)
        )

      Decimal.equal?(existing, candidate)
    else
      _other -> false
    end
  end

  defp same_subject?(income, attrs) do
    existing_isin = blank_to_nil(value(income, :isin))
    candidate_isin = blank_to_nil(attr(attrs, :isin))

    cond do
      existing_isin && candidate_isin -> existing_isin == candidate_isin
      true -> names_match?(value(income, :name), attr(attrs, :name))
    end
  end

  defp names_match?(left, right) do
    left = normalize_text(left)
    right = normalize_text(right)

    left != "" and right != "" and
      (String.contains?(left, right) or String.contains?(right, left))
  end

  ## Helpers

  defp attr(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))

  defp value(%CapitalIncome{} = income, key), do: Map.get(income, key)
  defp value(attrs, key) when is_map(attrs), do: attr(attrs, key)

  defp raw_text(nil), do: ""

  defp raw_text(raw) when is_map(raw) do
    raw
    |> Map.values()
    |> Enum.flat_map(fn
      value when is_binary(value) -> [value]
      value when is_map(value) -> [raw_text(value)]
      value when is_list(value) -> [raw_text(value)]
      _other -> []
    end)
    |> Enum.join(" ")
  end

  defp raw_text(raw) when is_list(raw), do: Enum.map_join(raw, " ", &raw_text/1)
  defp raw_text(_raw), do: ""

  defp parse_decimal(nil), do: nil

  defp parse_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {%Decimal{} = decimal, ""} -> decimal
      _other -> nil
    end
  end

  defp parse_decimal(%Decimal{} = decimal), do: decimal
  defp parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp parse_decimal(value) when is_float(value), do: Decimal.from_float(value)
  defp parse_decimal(_value), do: nil

  defp normalize_bank(nil), do: nil
  defp normalize_bank(bank), do: normalize_text(bank)

  defp normalize_text(nil), do: ""

  defp normalize_text(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.replace("ä", "ae")
    |> String.replace("ö", "oe")
    |> String.replace("ü", "ue")
    |> String.replace("ß", "ss")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp normalize_text(value), do: normalize_text(to_string(value))

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    if present?(value), do: String.trim(value), else: nil
  end
end
