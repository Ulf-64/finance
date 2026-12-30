defmodule Finance.TransactionGroup do
  @moduledoc """
  A category, including its optional budget.

  The budget amount is the limit for one full period of `budget_interval`
  (monthly, quarterly or yearly) — not a monthly equivalent. `apply_to_account`
  narrows the budget to a single account; without it every account counts.

  `show_in_reports` hides the category from the budget list on `/reports` and
  the dashboard, `show_in_diagrams` from the category ring on `/reports`.

  `transfer` marks money moved between own accounts or assets (Tagesgeld,
  Bitcoin): its bookings are neither income nor expenses. With `net_refunds`
  a positive booking of the category is a refund that lowers its expenses
  instead of counting as income.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Transaction

  @budget_intervals ~w(monthly quarterly yearly)

  schema "transaction_groups" do
    field :name, :string
    field :budget_amount, :decimal
    field :budget_interval, :string, default: "monthly"
    field :color, :string
    field :show_in_reports, :boolean, default: true
    field :show_in_diagrams, :boolean, default: true
    field :transfer, :boolean, default: false
    field :net_refunds, :boolean, default: false
    # Set by Finance.Tax.Deductions.put_items/2, never cast from the category form.
    field :tax_item, :string

    # Budgets and category reports are formed in this currency only
    # (SPECIFICATION.md §6.11.5); bookings in other currencies never mix in.
    field :currency, :string, default: "EUR"

    # Fields from an external source (MoneyMoney import) that have no own
    # column. Never cast from user input.
    field :raw, :map

    belongs_to :user, Finance.Accounts.User
    belongs_to :category_group, Finance.CategoryGroup
    belongs_to :apply_to_account, Finance.Account, foreign_key: :apply_to_account_id
    has_many :transactions, Transaction, foreign_key: :group_id

    timestamps()
  end

  def budget_intervals, do: @budget_intervals

  def budget_interval_label("monthly"), do: "monatlich"
  def budget_interval_label("quarterly"), do: "quartalsweise"
  def budget_interval_label("yearly"), do: "jährlich"
  def budget_interval_label(other), do: other

  @doc """
  Start and end date of the budget period containing `date`.
  """
  @spec budget_period(String.t(), Date.t()) :: {Date.t(), Date.t()}
  def budget_period("quarterly", %Date{} = date) do
    start = Date.new!(date.year, div(date.month - 1, 3) * 3 + 1, 1)
    {start, start |> Date.shift(month: 3) |> Date.add(-1)}
  end

  def budget_period("yearly", %Date{} = date) do
    {Date.new!(date.year, 1, 1), Date.new!(date.year, 12, 31)}
  end

  def budget_period(_monthly, %Date{} = date),
    do: {Date.beginning_of_month(date), Date.end_of_month(date)}

  @doc """
  The budget expressed per month. The category report draws a monthly series,
  so a quarterly or yearly limit is compared on a monthly-share basis.
  """
  def budget_monthly_share(%__MODULE__{budget_amount: nil}), do: nil

  def budget_monthly_share(%__MODULE__{budget_amount: amount, budget_interval: interval}) do
    amount
    |> Decimal.div(budget_months(interval))
    |> Decimal.round(2)
  end

  @doc "Number of months one budget period spans."
  def budget_months("quarterly"), do: 3
  def budget_months("yearly"), do: 12
  def budget_months(_monthly), do: 1

  def changeset(group, attrs) do
    group
    |> cast(attrs, [
      :name,
      :budget_amount,
      :budget_interval,
      :color,
      :apply_to_account_id,
      :show_in_reports,
      :show_in_diagrams,
      :transfer,
      :net_refunds,
      :category_group_id,
      :currency
    ])
    |> update_change(:color, &normalize_color/1)
    |> validate_required([:name])
    |> validate_number(:budget_amount, greater_than_or_equal_to: 0)
    |> validate_inclusion(:budget_interval, @budget_intervals)
    |> validate_format(:currency, ~r/^[A-Z]{3}$/,
      message: "muss ein dreibuchstabiger Währungscode sein (z.B. EUR)"
    )
    |> validate_format(:color, ~r/^#[0-9a-fA-F]{6}$/,
      message: "muss ein Hex-Wert wie #4f46e5 sein"
    )
    |> unique_constraint(:name, name: :transaction_groups_user_id_name_index)
    |> foreign_key_constraint(:category_group_id)
    |> foreign_key_constraint(:apply_to_account_id)
  end

  # Accepts `4f46e5` as well as `#4f46e5`; blank clears the color.
  defp normalize_color(nil), do: nil

  defp normalize_color(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      "#" <> _ = hex -> hex
      hex -> "#" <> hex
    end
  end

  defp normalize_color(value), do: value
end
