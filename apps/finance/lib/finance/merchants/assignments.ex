defmodule Finance.Merchants.Assignments do
  @moduledoc """
  User-defined merchant assignments and their effect on bookings.

  The merchant of a booking is normally derived from its counterparty. Some
  bookings name the real merchant only in the purpose text, e.g. girocard
  payments the bank collects in its own name. An assignment matches those
  with a rule expression and stores its name in `transactions.merchant`,
  which `FinanceWeb.MerchantIcon` and
  `Finance.Transactions.SubscriptionDetector` prefer over the counterparty.

  The oldest matching assignment wins. `apply_all/1` recomputes the column for all
  of a user's bookings; it runs after an assignment changes and after new
  bookings arrive.
  """

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Merchants.Assignment
  alias Finance.Repo
  alias Finance.Rule.Expression
  alias Finance.Transaction
  alias Finance.Transactions

  @doc "The user's assignments, oldest first (the order in which they win)."
  def list(%Scope{} = scope) do
    from(a in Assignment, where: a.user_id == ^scope.user.id, order_by: [asc: a.id])
    |> Repo.all()
  end

  def change(%Assignment{} = assignment, attrs \\ %{}),
    do: Assignment.changeset(assignment, attrs)

  @doc """
  Creates an assignment and applies all assignments. Returns
  `{:ok, assignment, changed}` with the number of bookings whose merchant
  changed.
  """
  def create(%Scope{} = scope, attrs) do
    with {:ok, assignment} <-
           %Assignment{user_id: scope.user.id} |> Assignment.changeset(attrs) |> Repo.insert() do
      {:ok, assignment, apply_all(scope.user.id)}
    end
  end

  @doc "Deletes an assignment; its bookings fall back to the next match or the counterparty."
  def delete(%Scope{} = scope, id) do
    case Repo.get_by(Assignment, id: id, user_id: scope.user.id) do
      nil ->
        {:error, :not_found}

      assignment ->
        Repo.delete!(assignment)
        {:ok, apply_all(scope.user.id)}
    end
  end

  @doc """
  Recomputes `transactions.merchant` for all bookings of `user_id` and
  returns how many changed. Without assignments only stale values are
  cleared.
  """
  def apply_all(user_id) do
    assignments =
      from(a in Assignment, where: a.user_id == ^user_id, order_by: [asc: a.id])
      |> Repo.all()
      |> Enum.map(fn a -> %{a | compiled: compile(a.expression)} end)
      |> Enum.reject(&is_nil(&1.compiled))

    transactions =
      if assignments == [] do
        from(t in Transaction, where: t.user_id == ^user_id and not is_nil(t.merchant))
      else
        from(t in Transaction, where: t.user_id == ^user_id, preload: :account)
      end
      |> Repo.all()

    changed =
      transactions
      |> Enum.map(&{&1, merchant_for(&1, assignments)})
      |> Enum.reject(fn {t, merchant} -> t.merchant == merchant end)
      |> Enum.group_by(fn {_t, merchant} -> merchant end, fn {t, _merchant} -> t.id end)
      |> Enum.reduce(0, fn {merchant, ids}, acc ->
        {count, _} =
          from(t in Transaction, where: t.id in ^ids)
          |> Repo.update_all(set: [merchant: merchant])

        acc + count
      end)

    if changed > 0, do: Transactions.broadcast(user_id, {:transactions_bulk_updated, changed})
    changed
  end

  defp merchant_for(transaction, assignments) do
    Enum.find_value(assignments, fn a ->
      if Expression.matches?(a.compiled, transaction), do: a.name
    end)
  end

  defp compile(source) do
    case Expression.parse(source) do
      {:ok, ast} -> ast
      {:error, _message} -> nil
    end
  end
end
