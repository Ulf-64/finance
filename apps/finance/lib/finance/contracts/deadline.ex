defmodule Finance.Contracts.Deadline do
  @moduledoc """
  The next cancellation deadline of a contract from its notice terms.

  - `notice_basis: "term_end"`: the contract runs until `ends_on` and, with
    `renewal_months`, renews by that many months unless cancelled
    `notice_months` before the end. Without renewal it simply ends, and
    once its deadline has passed there is nothing left to cancel.
  - `notice_basis: "month_end"`: cancellable to any month end, at the
    earliest at the end of the month of `ends_on` (minimum term) if set.

  The deadline is the last day the cancellation has to arrive: the notice
  period ends on the contract end and starts the day after the deadline, so
  "1 month to 30.04." means by 31.03. and "1 month to 31.03." by 28.02.
  When in doubt this errs early, never late.
  """

  alias Finance.Contract

  @type t :: %{deadline: Date.t(), ends_on: Date.t()}

  @doc """
  The first deadline on or after `today` with the contract end it applies to,
  or `nil` when the notice terms are incomplete or nothing is left to cancel.
  """
  @spec next(Contract.t(), Date.t()) :: t() | nil
  def next(%Contract{notice_months: nil}, _today), do: nil

  def next(%Contract{notice_basis: "month_end"} = contract, today) do
    first = Date.end_of_month(contract.ends_on || today)
    find(first, contract.notice_months, today, &Date.end_of_month(Date.shift(&1, month: 1)))
  end

  def next(%Contract{ends_on: %Date{} = ends_on} = contract, today) do
    advance =
      case contract.renewal_months do
        months when is_integer(months) and months > 0 -> &renew(&1, months)
        _ -> nil
      end

    find(ends_on, contract.notice_months, today, advance)
  end

  def next(%Contract{}, _today), do: nil

  @doc "The last day a cancellation for a contract ending on `ends_on` must arrive."
  @spec deadline(Date.t(), non_neg_integer()) :: Date.t()
  def deadline(ends_on, notice_months) do
    ends_on
    |> Date.add(1)
    |> Date.shift(month: -notice_months)
    |> Date.add(-1)
  end

  defp find(ends_on, notice_months, today, advance) do
    deadline = deadline(ends_on, notice_months)

    cond do
      Date.compare(deadline, today) != :lt -> %{deadline: deadline, ends_on: ends_on}
      advance -> find(advance.(ends_on), notice_months, today, advance)
      true -> nil
    end
  end

  # Counted from the day after the end, so a term ending on a month end
  # renews to a month end (30.04. + 12 months = 30.04., not 31.03.).
  defp renew(ends_on, months) do
    ends_on |> Date.add(1) |> Date.shift(month: months) |> Date.add(-1)
  end
end
