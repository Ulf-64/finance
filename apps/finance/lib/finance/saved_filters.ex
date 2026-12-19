defmodule Finance.SavedFilters do
  @moduledoc """
  CRUD for user-defined transaction-list filters.
  """

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Repo
  alias Finance.SavedFilter

  def list(%Scope{} = scope) do
    SavedFilter
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> Repo.all()
  end

  def create(%Scope{} = scope, name, params) when is_map(params) do
    %SavedFilter{user_id: scope.user.id}
    |> SavedFilter.changeset(%{name: name, params: params})
    |> Repo.insert()
  end

  def delete(%Scope{} = scope, id) do
    case Repo.get_by(SavedFilter, id: id, user_id: scope.user.id) do
      nil -> {:error, :not_found}
      filter -> Repo.delete(filter)
    end
  end
end
