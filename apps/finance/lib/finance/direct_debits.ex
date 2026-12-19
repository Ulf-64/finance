defmodule Finance.DirectDebits do
  @moduledoc """
  SEPA direct debits with the user as creditor.

  Mandates are the master data; a collection is one debit of a mandate. PSD2
  payment initiation cannot submit direct debits, so collections stay local
  drafts until a pain.008 file is exported and handed to the bank. The same
  pain.008 format can be imported to create mandates and drafts from an
  existing file.
  """

  import Ecto.Query, warn: false

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.DirectDebits.{Collection, Mandate, Pain008Importer}
  alias Finance.Repo

  ## Mandates

  def list_mandates(%Scope{} = scope) do
    from(m in Mandate,
      where: m.user_id == ^scope.user.id,
      order_by: [desc: m.active, asc: m.debtor_name, asc: m.mandate_reference]
    )
    |> Repo.all()
  end

  def list_active_mandates(%Scope{} = scope) do
    from(m in Mandate,
      where: m.user_id == ^scope.user.id and m.active == true,
      order_by: [asc: m.debtor_name, asc: m.mandate_reference]
    )
    |> Repo.all()
  end

  def get_mandate!(%Scope{} = scope, id) do
    Repo.get_by!(Mandate, id: id, user_id: scope.user.id)
  end

  def change_mandate(%Mandate{} = mandate, attrs \\ %{}), do: Mandate.changeset(mandate, attrs)

  def create_mandate(%Scope{} = scope, attrs) do
    %Mandate{user_id: scope.user.id}
    |> Mandate.changeset(attrs)
    |> Repo.insert()
  end

  def update_mandate(%Scope{} = scope, %Mandate{} = mandate, attrs) do
    mandate
    |> owned_mandate!(scope)
    |> Mandate.changeset(attrs)
    |> Repo.update()
  end

  def delete_mandate(%Scope{} = scope, %Mandate{} = mandate) do
    mandate
    |> owned_mandate!(scope)
    |> Repo.delete()
  end

  ## Collections

  def list_collections(%Scope{} = scope) do
    from(c in Collection,
      where: c.user_id == ^scope.user.id,
      order_by: [desc: c.collection_date, desc: c.id],
      preload: [:account]
    )
    |> Repo.all()
  end

  def list_draft_collections(%Scope{} = scope) do
    from(c in Collection,
      where: c.user_id == ^scope.user.id and c.status == "draft",
      order_by: [asc: c.collection_date, asc: c.id],
      preload: [:account]
    )
    |> Repo.all()
  end

  def get_collection!(%Scope{} = scope, id) do
    Collection
    |> where(user_id: ^scope.user.id, id: ^id)
    |> preload([:account])
    |> Repo.one!()
  end

  def change_collection(%Collection{} = collection, attrs \\ %{}),
    do: Collection.changeset(collection, attrs)

  @doc """
  Changeset for the collection form. Fills the mandate snapshot before
  validation, so the form does not complain about debtor fields the user
  never enters.
  """
  def change_collection_with_mandate(%Scope{} = scope, %Collection{} = collection, attrs) do
    attrs = stringify_keys(attrs)

    attrs =
      case owned_mandate(scope, attrs) do
        {:ok, mandate} -> Map.merge(attrs, mandate_snapshot(mandate))
        {:error, _reason} -> attrs
      end

    Collection.changeset(collection, attrs)
  end

  @doc "Stores a collection as a draft, copying the mandate details onto it."
  def create_collection(%Scope{} = scope, attrs) do
    with {:ok, account} <- owned_account(scope, attrs),
         {:ok, mandate} <- collectable_mandate(scope, attrs) do
      %Collection{user_id: scope.user.id}
      |> Collection.changeset(snapshot_attrs(attrs, mandate, account))
      |> Repo.insert()
      |> preload_collection()
    end
  end

  @doc "Updates a collection that has not been exported yet."
  def update_collection(%Scope{} = scope, %Collection{} = collection, attrs) do
    with {:ok, collection} <- fetch_draft(scope, collection),
         {:ok, account} <- owned_account(scope, attrs),
         {:ok, mandate} <- collectable_mandate(scope, attrs) do
      collection
      |> Collection.changeset(snapshot_attrs(attrs, mandate, account))
      |> Repo.update()
      |> preload_collection()
    end
  end

  def delete_collection(%Scope{} = scope, %Collection{} = collection) do
    with {:ok, collection} <- fetch_draft(scope, collection) do
      Repo.delete(collection)
    end
  end

  @doc "Marks the given drafts as exported and returns the number of rows."
  def mark_exported(%Scope{} = scope, collections) do
    ids = Enum.map(collections, & &1.id)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      from(c in Collection,
        where: c.user_id == ^scope.user.id and c.id in ^ids and c.status == "draft"
      )
      |> Repo.update_all(set: [status: "exported", exported_at: now])

    count
  end

  ## pain.008

  @doc """
  Imports a pain.008 file: creates or refreshes the mandates it references and
  stores every contained debit as a draft collection.
  """
  def import_pain008(%Scope{} = scope, binary, opts \\ []) do
    Pain008Importer.import(scope, binary, opts)
  end

  @doc """
  Creates or refreshes a mandate by creditor ID and mandate reference.
  Used by the pain.008 importer.
  """
  def upsert_mandate(%Scope{} = scope, attrs) do
    attrs = stringify_keys(attrs)

    case Repo.get_by(Mandate,
           user_id: scope.user.id,
           creditor_id: attrs["creditor_id"],
           mandate_reference: attrs["mandate_reference"]
         ) do
      nil -> create_mandate(scope, attrs)
      %Mandate{} = mandate -> update_mandate(scope, mandate, attrs)
    end
  end

  @doc false
  def duplicate_collection?(%Scope{} = scope, attrs) do
    attrs = stringify_keys(attrs)

    amounts =
      from(c in Collection,
        where:
          c.user_id == ^scope.user.id and
            c.mandate_reference == ^attrs["mandate_reference"] and
            c.collection_date == ^attrs["collection_date"] and
            c.end_to_end_id == ^attrs["end_to_end_id"],
        select: c.amount
      )
      |> Repo.all()

    Enum.any?(amounts, &Decimal.equal?(&1, attrs["amount"]))
  end

  ## Helpers

  defp snapshot_attrs(attrs, mandate, account) do
    attrs = stringify_keys(attrs)

    attrs
    |> Map.merge(mandate_snapshot(mandate))
    |> Map.merge(%{
      "account_id" => account.id,
      "sequence_type" => presence(attrs["sequence_type"]) || mandate.sequence_type,
      "local_instrument" => presence(attrs["local_instrument"]) || mandate.local_instrument
    })
  end

  defp mandate_snapshot(mandate) do
    %{
      "mandate_id" => mandate.id,
      "creditor_id" => mandate.creditor_id,
      "mandate_reference" => mandate.mandate_reference,
      "mandate_date" => mandate.mandate_date,
      "debtor_name" => mandate.debtor_name,
      "debtor_iban" => mandate.debtor_iban,
      "debtor_bic" => mandate.debtor_bic,
      "sequence_type" => mandate.sequence_type,
      "local_instrument" => mandate.local_instrument
    }
  end

  defp collectable_mandate(scope, attrs) do
    with {:ok, mandate} <- owned_mandate(scope, attrs) do
      if mandate.active, do: {:ok, mandate}, else: {:error, :mandate_inactive}
    end
  end

  defp owned_mandate(%Scope{} = scope, attrs) do
    case value(attrs, :mandate_id) do
      nil ->
        {:error, :missing_mandate}

      id ->
        case Repo.get_by(Mandate, id: id, user_id: scope.user.id) do
          nil -> {:error, :mandate_not_found}
          %Mandate{} = mandate -> {:ok, mandate}
        end
    end
  end

  defp owned_account(%Scope{} = scope, attrs) do
    case value(attrs, :account_id) do
      nil ->
        {:error, :missing_account}

      id ->
        case Repo.get_by(Account, id: id, user_id: scope.user.id) do
          nil -> {:error, :account_not_found}
          %Account{} = account -> {:ok, account}
        end
    end
  end

  defp fetch_draft(%Scope{} = scope, %Collection{} = collection) do
    case Repo.get_by(Collection, id: collection.id, user_id: scope.user.id) do
      nil ->
        {:error, :collection_not_found}

      %Collection{} = collection ->
        if Collection.draft?(collection), do: {:ok, collection}, else: {:error, :not_a_draft}
    end
  end

  defp preload_collection({:ok, collection}), do: {:ok, Repo.preload(collection, :account)}

  defp preload_collection(error), do: error

  defp owned_mandate!(%Mandate{} = mandate, %Scope{} = scope) do
    Repo.get_by!(Mandate, id: mandate.id, user_id: scope.user.id)
  end

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp value(attrs, key) do
    case Map.get(attrs, to_string(key)) || Map.get(attrs, key) do
      "" -> nil
      value -> value
    end
  end

  defp presence(nil), do: nil

  defp presence(value) do
    case to_string(value) do
      "" -> nil
      trimmed -> String.trim(trimmed)
    end
  end
end
