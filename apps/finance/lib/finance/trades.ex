defmodule Finance.Trades do
  @moduledoc """
  The Trades context: securities trades per depot, imported from the brokers.

  Trades have no `user_id` of their own; ownership is inherited through the
  depot, like holdings. Every read joins to the depot to stay scoped.
  """
  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.Depot
  alias Finance.Repo
  alias Finance.Trade

  @doc """
  Inserts the trades of `depot` that are not stored yet.

  A trade whose `[source, external_id]` already exists for the depot is left
  untouched, so re-running a broker sync creates no duplicates. All trades are
  validated first; one invalid trade inserts nothing.

  Returns `{:ok, inserted_count}` or `{:error, changeset}`.
  """
  def upsert_trades(%Depot{id: depot_id}, attrs_list) when is_list(attrs_list) do
    changesets = Enum.map(attrs_list, &Trade.changeset(%Trade{depot_id: depot_id}, &1))

    case Enum.find(changesets, &(not &1.valid?)) do
      nil ->
        Repo.transaction(fn ->
          Enum.count(changesets, fn changeset ->
            # On a conflict the returned struct has no id: nothing was inserted.
            %Trade{id: id} =
              Repo.insert!(changeset,
                on_conflict: :nothing,
                conflict_target: [:depot_id, :source, :external_id]
              )

            not is_nil(id)
          end)
        end)

      invalid ->
        {:error, invalid}
    end
  end

  @doc """
  Lists the user's trades in execution order (oldest first, the order FIFO
  needs).

  Options:

    * `:depot_id` – only trades of this depot
    * `:isin` – only trades of this security
    * `:year` – only trades executed in this calendar year (UTC)
  """
  def list_trades(%Scope{} = scope, opts \\ []) do
    from(t in Trade, join: d in assoc(t, :depot), where: d.user_id == ^scope.user.id)
    |> filter(:depot_id, opts[:depot_id])
    |> filter(:isin, opts[:isin])
    |> filter(:year, opts[:year])
    |> order_by([t], asc: t.executed_at, asc: t.id)
    |> Repo.all()
  end

  defp filter(query, _key, nil), do: query
  defp filter(query, :depot_id, id), do: where(query, [t], t.depot_id == ^id)
  defp filter(query, :isin, isin), do: where(query, [t], t.isin == ^String.upcase(isin))

  defp filter(query, :year, year) when is_integer(year) do
    from = DateTime.new!(Date.new!(year, 1, 1), ~T[00:00:00], "Etc/UTC")
    to = DateTime.new!(Date.new!(year + 1, 1, 1), ~T[00:00:00], "Etc/UTC")
    where(query, [t], t.executed_at >= ^from and t.executed_at < ^to)
  end
end
