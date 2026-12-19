defmodule Finance.Savings do
  @moduledoc """
  Context for `SavingsGoal` records. Standalone domain — no FK to anything else.
  """

  import Ecto.Query, warn: false

  alias Finance.Accounts.Scope
  alias Finance.Repo
  alias Finance.SavingsGoal

  def list_goals(%Scope{} = scope) do
    SavingsGoal
    |> where(user_id: ^scope.user.id)
    |> order_by(asc: :name)
    |> Repo.all()
  end

  def get_goal!(%Scope{} = scope, id),
    do: Repo.get_by!(SavingsGoal, id: id, user_id: scope.user.id)

  def create_goal(%Scope{} = scope, attrs) do
    %SavingsGoal{user_id: scope.user.id}
    |> SavingsGoal.changeset(attrs)
    |> Repo.insert()
  end

  def update_goal(%SavingsGoal{} = goal, attrs) do
    goal
    |> SavingsGoal.changeset(attrs)
    |> Repo.update()
  end

  def delete_goal(%SavingsGoal{} = goal), do: Repo.delete(goal)

  def change_goal(%SavingsGoal{} = goal, attrs \\ %{}),
    do: SavingsGoal.changeset(goal, attrs)
end
