defmodule Finance.StandingOrders do
  @moduledoc """
  Locally managed standing orders and the planned payments they produce.

  Enable Banking's PSD2 API neither reads nor creates standing orders. The
  schedule therefore lives in this app; when a due date arrives the
  `Finance.Payments.StandingOrderWorker` puts a draft into the outbox. Nothing
  is sent without the customer's bank approval.
  """

  import Ecto.Query, warn: false, except: [update: 3]

  require Logger

  alias Finance.Account
  alias Finance.Accounts.Scope
  alias Finance.Payments
  alias Finance.Payments.StandingOrder
  alias Finance.Repo

  def list(%Scope{} = scope) do
    from(o in StandingOrder,
      where: o.user_id == ^scope.user.id,
      order_by: [asc: o.next_due_on, asc: o.creditor_name],
      preload: [:account]
    )
    |> Repo.all()
  end

  def get!(%Scope{} = scope, id) do
    StandingOrder
    |> where(user_id: ^scope.user.id, id: ^id)
    |> preload(:account)
    |> Repo.one!()
  end

  def change(%StandingOrder{} = order, attrs \\ %{}),
    do: StandingOrder.changeset(order, attrs)

  def create(%Scope{} = scope, attrs) do
    with {:ok, attrs} <- validate_account(scope, attrs) do
      %StandingOrder{user_id: scope.user.id}
      |> StandingOrder.changeset(attrs)
      |> Repo.insert()
    end
  end

  def update(%Scope{} = scope, %StandingOrder{} = order, attrs) do
    with {:ok, attrs} <- validate_account(scope, attrs) do
      order
      |> get_owned!(scope)
      |> StandingOrder.changeset(attrs)
      |> Repo.update()
    end
  end

  def delete(%Scope{} = scope, %StandingOrder{} = order) do
    order
    |> get_owned!(scope)
    |> Repo.delete()
  end

  @doc """
  Creates a draft for every standing order due on or before `date` and
  advances its next due date past that day.

  Returns the number of drafts created.
  """
  def materialize_due(date \\ Date.utc_today()) do
    due =
      from(o in StandingOrder,
        where: o.active == true and o.next_due_on <= ^date,
        order_by: [asc: o.next_due_on],
        preload: [:user]
      )
      |> Repo.all()

    Enum.reduce(due, 0, fn order, count ->
      scope = Scope.for_user(order.user)

      case Payments.create_draft(scope, draft_attrs(order)) do
        {:ok, _draft} ->
          advance!(order, date)
          count + 1

        {:error, reason} ->
          Logger.warning(
            "standing order #{order.id} could not create a draft: #{inspect(reason)}"
          )

          count
      end
    end)
  end

  @doc """
  Planned occurrences of all active standing orders up to `until_date`,
  earliest first.
  """
  def planned(%Scope{} = scope, until_date \\ Date.shift(Date.utc_today(), month: 12)) do
    scope
    |> list()
    |> Enum.flat_map(fn order ->
      order
      |> occurrences(until_date)
      |> Enum.map(&%{order: order, date: &1})
    end)
    |> Enum.sort_by(& &1.date, Date)
  end

  def occurrences(%StandingOrder{} = order, until_date) do
    if order.active do
      from = Enum.max([order.next_due_on, Date.utc_today()], Date)

      order
      |> schedule()
      |> Stream.drop_while(&(Date.compare(&1, from) == :lt))
      |> Stream.take_while(&(Date.compare(&1, until_date) != :gt))
      |> Stream.take_while(&(is_nil(order.end_on) or Date.compare(&1, order.end_on) != :gt))
      |> Enum.to_list()
    else
      []
    end
  end

  # All due dates of the schedule, each computed from the anchor so month-end
  # dates are clamped per month instead of drifting.
  defp schedule(%StandingOrder{} = order) do
    anchor = order.anchor_on || order.next_due_on
    Stream.map(Stream.iterate(0, &(&1 + 1)), &shift(anchor, order.interval, &1))
  end

  @doc "Shifts `date` by `n` intervals."
  def shift(%Date{} = date, "weekly", n), do: Date.shift(date, week: n)
  def shift(%Date{} = date, "quarterly", n), do: Date.shift(date, month: 3 * n)
  def shift(%Date{} = date, "yearly", n), do: Date.shift(date, year: n)
  def shift(%Date{} = date, _monthly, n), do: Date.shift(date, month: n)

  # Moves the next due date to the first occurrence after `today`; missed
  # periods are skipped, so at most one draft is created per run.
  defp advance!(order, today) do
    next =
      order
      |> schedule()
      |> Enum.find(fn date ->
        Date.compare(date, today) == :gt and Date.compare(date, order.next_due_on) == :gt
      end)

    active = is_nil(order.end_on) or Date.compare(next, order.end_on) != :gt

    order
    |> Ecto.Changeset.change(%{next_due_on: next, active: active})
    |> Repo.update!()
  end

  defp draft_attrs(order) do
    %{
      "account_id" => order.account_id,
      "payment_type" => order.payment_type,
      "creditor_name" => order.creditor_name,
      "creditor_iban" => order.creditor_iban,
      "creditor_bic" => order.creditor_bic,
      "amount" => order.amount,
      "currency" => order.currency,
      "remittance" => order.remittance,
      "end_to_end_id" => order.end_to_end_id,
      "requested_execution_date" => order.next_due_on
    }
  end

  defp validate_account(scope, attrs) do
    case account_id(attrs) do
      nil ->
        {:ok, attrs}

      id ->
        case Repo.get_by(Account, id: id, user_id: scope.user.id) do
          nil -> {:error, :account_not_found}
          %Account{} -> {:ok, attrs}
        end
    end
  end

  defp account_id(attrs) do
    case Map.get(attrs, "account_id") || Map.get(attrs, :account_id) do
      nil -> nil
      "" -> nil
      id when is_integer(id) -> id
      id when is_binary(id) -> id
    end
  end

  defp get_owned!(%StandingOrder{} = order, %Scope{} = scope) do
    Repo.get_by!(StandingOrder, id: order.id, user_id: scope.user.id)
  end
end
